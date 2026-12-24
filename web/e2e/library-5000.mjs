// backlog-v1.md L7.8, "A library of ordinary size", in the web client: how long
// the library takes to show its first books, and whether scrolling through
// the next pages stalls (main-thread tasks over 100 ms), on a server with
// thousands of books. Prints the numbers for the backlog.
//
// More books come by themselves near the end of the shelf, and only the rows on
// screen are drawn (backlog B16.12).
//
//   node e2e/library-5000.mjs http://localhost:18090 [books to scroll through]
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://localhost:18090'
const reach = Number(process.argv[3] ?? 1000)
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
await page.goto(base + '/?shelf=all&view=books')
await page.waitForFunction(() => document.querySelectorAll('main ul li').length >= 12, null, { timeout: 30_000 })
const firstBooks = Date.now() - opened
const shown = await page.evaluate(() => document.querySelectorAll('main ul li').length)
console.log(`library of ${total}: first ${shown} books on screen in ${firstBooks} ms`)
await page.evaluate(() => { globalThis.__longTasks = [] })

const count = () => page.evaluate(() => document.querySelectorAll('main ul li').length)
const target = Math.min(reach, total)
await page.evaluate(() => {
  globalThis.__frames = []
  let last = performance.now()
  const frame = (now) => { globalThis.__frames.push(now - last); last = now; requestAnimationFrame(frame) }
  requestAnimationFrame(frame)
})
await page.mouse.move(700, 500)
const scrolled = Date.now()
let listed = shown, blank = 0
while (listed < target && Date.now() - scrolled < 60_000) {
  await page.mouse.wheel(0, 900)
  await page.waitForTimeout(50)
  // The end of the shelf on screen means that the next books came too late.
  if (await page.getByRole('button', { name: /^(Load more books|Loading…)$/ }).evaluateAll((all) => all.some((b) => b.getBoundingClientRect().top < innerHeight))) blank++
  listed = await count()
}
const seconds = (Date.now() - scrolled) / 1000
const { tasks, frames } = await page.evaluate(() => ({ tasks: globalThis.__longTasks, frames: globalThis.__frames }))
const stalls = tasks.filter((d) => d > 100)
frames.sort((a, b) => a - b)
console.log(`scrolled to ${listed} books in ${seconds.toFixed(1)} s; the end was in view ${blank} times`)
console.log(`frames: 95% within ${frames[Math.floor(frames.length * 0.95)].toFixed(1)} ms, slowest ${frames.at(-1).toFixed(0)} ms`)
console.log(`${tasks.length} tasks over 50 ms, ${stalls.length} over 100 ms${stalls.length ? ` (${stalls.join(', ')} ms)` : ''}`)
if (process.env.SHOT) await page.screenshot({ path: process.env.SHOT })
await browser.close()
assert.ok(firstBooks < 2000, `the library took ${firstBooks} ms to show its first books (target < 2 s)`)
assert.ok(listed >= target, `only ${listed} of ${target} books came`)
