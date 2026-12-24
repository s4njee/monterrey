// Tries the prototype in Chromium: node try.mjs <book.epub> [screenshot.png]
import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import assert from 'node:assert/strict'

const { chromium } = createRequire(import.meta.url)('playwright')
const [book, shot] = process.argv.slice(2)
const here = new URL('.', import.meta.url)
const server = createServer(async (request, response) => {
  const name = request.url === '/' ? 'index.html' : request.url.slice(1)
  if (!['index.html', 'epub.js'].includes(name)) return response.writeHead(404).end()
  response.writeHead(200, { 'Content-Type': name.endsWith('.js') ? 'text/javascript' : 'text/html' }).end(await readFile(new URL(name, here)))
}).listen(0, '127.0.0.1')
await new Promise((done) => server.once('listening', done))
const browser = await chromium.launch()
try {
  const page = await browser.newPage({ viewport: { width: 1300, height: 800 } })
  page.on('pageerror', (error) => { throw error })
  await page.goto(`http://127.0.0.1:${server.address().port}/`)
  const began = Date.now()
  await page.setInputFiles('#open', book)
  await page.waitForFunction(() => document.querySelector('#files button'))
  console.log(`opened in ${Date.now() - began} ms, ${await page.locator('#problems li').count()} problems`)
  const source = page.locator('#source'), status = page.locator('#status'), before = await source.inputValue()
  const frame = page.frameLocator('#preview')

  await source.fill(before.replace(/<body[^>]*>/, '$&<p id="tried">Tried here</p>'))
  await frame.locator('#tried').waitFor()
  assert.equal(await status.textContent(), 'Not saved')
  if (shot) await page.screenshot({ path: shot })
  const [download] = await Promise.all([page.waitForEvent('download'), page.click('#save')])
  await download.saveAs(shot ? `${shot}.epub` : '/tmp/epub-editor-try.epub')

  await page.waitForTimeout(1100)
  await source.fill(before.replace('</body>', '<b></body>'))
  await page.waitForFunction(() => document.querySelector('#problems .error'))
  assert.equal(await page.locator('#save').isDisabled(), true, 'a broken book can’t be saved')
  await page.click('#undo')
  assert.match(await source.inputValue(), /Tried here/)
  await page.click('#undo')
  assert.equal(await source.inputValue(), before)
  await page.click('#redo')
  assert.match(await source.inputValue(), /Tried here/)
  console.log('passed')
} finally {
  await browser.close()
  server.close()
}
