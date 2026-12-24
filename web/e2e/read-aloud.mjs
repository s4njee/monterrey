// Read aloud (backlog B15.5) in an EPUB and a PDF, with a stand-in for the browser's voices that says what it's given.
// Requires a disposable Monterrey server whose library is make_fixtures.py's (accessibility.sh starts one).
//   node e2e/read-aloud.mjs http://127.0.0.1:18084
// READING_TOOLS_USER and READING_TOOLS_PASSWORD sign in. CHROME names a browser.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { chromium } from 'playwright-core'

const axe = readFileSync(createRequire(import.meta.url).resolve('axe-core/axe.min.js'), 'utf8')
const base = process.argv[2] ?? 'http://127.0.0.1:18084'
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
try {
  const context = await browser.newContext({ viewport: { width: 700, height: 520 }, reducedMotion: 'reduce' })
  const signedIn = await context.request.post(`${base}/api/auth/login`, { headers: { 'X-Monterrey-CSRF': '1' }, data: {
    username: process.env.READING_TOOLS_USER ?? 'ada', password: process.env.READING_TOOLS_PASSWORD ?? 'a disposable password' } })
  assert.equal(signedIn.status(), 200)
  await context.addInitScript(() => {
    if (window.top !== window) return
    const said = window.__said = []
    const voices = [['Ann', 'en-US', true], ['Cloud', 'en-US', false], ['Bea', 'en-GB', true], ['Claire', 'fr-FR', true]]
      .map(([name, lang, localService]) => ({ name, lang, localService, voiceURI: name, default: false }))
    let now
    window.SpeechSynthesisUtterance = class { constructor(text) { this.text = text } }
    const synth = {
      getVoices: () => voices, addEventListener() {}, removeEventListener() {}, pause() {}, resume() {},
      speak(u) {
        // What's marked and shown is looked at while it's being said.
        said.push({ text: u.text, rate: u.rate, voice: u.voice?.name, page: document.querySelector('[data-page-announcement]')?.textContent })
        now = setTimeout(() => {
          u.onstart?.({})
          u.onboundary?.({ charIndex: Math.floor(u.text.length * 0.9) })
          now = setTimeout(() => u.onend?.({}), window.__slow ?? 60)
        }, 5)
      },
      cancel() { clearTimeout(now) },
    }
    Object.defineProperty(window, 'speechSynthesis', { value: synth })
  })
  const { items } = await (await context.request.get(`${base}/api/books?limit=200`)).json()
  const books = Object.fromEntries(items.map((book) => [book.title, book.id]))
  const page = await context.newPage()
  page.setDefaultTimeout(15_000)
  const failures = []
  page.on('pageerror', (error) => failures.push(error.message))
  const said = () => page.evaluate(() => window.__said)
  const until = (check, arg) => page.waitForFunction(check, arg, { polling: 30 })
  const bar = page.getByRole('group', { name: 'Read aloud' })
  const button = page.getByRole('button', { name: 'Read aloud', exact: true })

  // An EPUB, from its first page to its last.
  await page.goto(`${base}/read/${books['Notes and Links']}?page=1`)
  await page.locator('main').getByRole('button', { name: 'Next page' }).waitFor()
  await until(() => !document.querySelector('[aria-label="Read aloud"]')?.disabled)
  // Only the chapter on screen: Readium clears a hidden frame's marks when it shows it again.
  const marked = () => page.evaluate(() => [...document.querySelectorAll('[data-reader-surface] iframe')].filter((frame) => frame.style.visibility !== 'hidden').flatMap((frame) => {
    const highlights = frame.contentWindow?.CSS?.highlights
    return highlights ? [...highlights.values()].flatMap((one) => [...one].map((range) => range.toString().replace(/\s+/g, ' ').trim())) : []
  }))
  await page.evaluate(() => { window.__slow = 400 })
  await button.click()
  await bar.waitFor()
  await until(() => window.__said.length >= 3)
  const latest = (await said()).at(-1).text
  assert.ok((await marked()).some((text) => text === latest), `the sentence being said isn't marked: ${latest} / ${await marked()}`)
  assert.deepEqual(await bar.getByLabel('Voice').locator('option').allTextContents().then((all) => all.map((one) => one.split(' ·')[0])),
    ['Ann', 'Bea'], 'only the device’s own voices for the language')

  await bar.getByLabel('Speed').selectOption('2')
  await bar.getByLabel('Voice').selectOption('Bea')
  await until(() => window.__said.at(-1).rate === 2 && window.__said.at(-1).voice === 'Bea')

  // Pausing says nothing more, and going on starts the same sentence again.
  await bar.getByRole('button', { name: 'Pause reading' }).click()
  const paused = await said()
  await page.waitForTimeout(600)
  assert.equal((await said()).length, paused.length)
  await page.keyboard.press('r')
  await until((n) => window.__said.length > n, paused.length)
  assert.equal((await said())[paused.length].text, paused.at(-1).text)

  // Stops at the end of the chapter when asked, then goes on through every page to the end.
  await bar.getByLabel('Sleep timer').selectOption('chapter')
  await page.evaluate(() => { window.__slow = 20 })
  await bar.getByRole('button', { name: 'Go on reading' }).waitFor()
  assert.equal(await bar.getByLabel('Sleep timer').inputValue(), '')
  const atChapter = (await said()).length
  await bar.getByRole('button', { name: 'Go on reading' }).click()
  await bar.waitFor({ state: 'detached', timeout: 40_000 })
  const whole = await said()
  assert.ok(whole.length > atChapter)
  assert.ok(new Set(whole.map(({ page }) => page)).size > 2, 'the pages turned')
  await page.waitForTimeout(300)
  assert.ok(!(await marked()).includes(whole.at(-1).text), 'nothing stays marked')
  console.log(`ok   EPUB: ${whole.length} sentences, ${new Set(whole.map(({ page }) => page)).size} places`)

  // A PDF: its sentences are boxed on the page, across lines, and its pages turn.
  await page.goto(`${base}/read/${books['A Small Field Guide']}?page=1`)
  await until(() => document.querySelector('[data-quote-item]'))
  await page.evaluate(() => { window.__slow = 250 })
  await button.click()
  await page.locator('[data-pdf-match]').first().waitFor()
  await page.evaluate(() => { window.__slow = 10 })
  await bar.waitFor({ state: 'detached', timeout: 40_000 })
  const pdf = await said()
  assert.ok(new Set(pdf.map(({ page }) => page)).size > 1, 'the PDF’s pages turned')
  assert.equal(await page.locator('[data-pdf-match]').count(), 0)
  console.log(`ok   PDF: ${pdf.length} sentences, starting “${pdf[0].text.slice(0, 60)}”`)
  if (process.env.SAID) console.log(JSON.stringify({ whole: whole.map((s) => s.text), pdf: pdf.map((s) => s.text) }, null, 1))

  // On a phone the bar wraps instead of going over the edge.
  await page.setViewportSize({ width: 320, height: 640 })
  await page.goto(`${base}/read/${books['Notes and Links']}?page=1`)
  await until(() => !document.querySelector('[aria-label="Read aloud"]')?.disabled)
  await page.evaluate(() => { window.__slow = 5000 })
  await button.click()
  await bar.waitFor()
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'fits 320 pixels')
  for (const control of await bar.locator('button, select').all()) {
    const { x, width, height } = await control.boundingBox()
    assert.ok(x >= 0 && x + width <= 320 && height >= 24, 'a control of the bar is cut off or too small')
  }
  await page.evaluate(axe)
  const { violations } = await page.evaluate(() => window.axe.run('[data-reader-chrome]'))
  assert.deepEqual(violations.map(({ id, nodes }) => [id, nodes.map(({ html }) => html)]), [])
  if (process.env.SHOT) await page.screenshot({ path: process.env.SHOT })

  // Scrolling by itself makes way for reading aloud, which moves the page too (B3.11).
  await page.setViewportSize({ width: 1000, height: 640 })
  await page.evaluate(() => localStorage.setItem('monterrey.reading-aids', '{"scroll":true}'))
  await page.goto(`${base}/read/${books['Printed Pages']}?page=1`)
  await until(() => !document.querySelector('[aria-label="Read aloud"]')?.disabled)
  await page.getByRole('button', { name: 'Reading settings' }).click()
  await page.getByRole('switch', { name: 'Use for this book only' }).check()
  await page.getByRole('radio', { name: 'Scroll', exact: true }).click()
  await page.keyboard.press('Escape')
  const scrolling = page.getByRole('group', { name: 'Automatic scrolling' })
  await scrolling.getByRole('button', { name: 'Scroll' }).click()
  await scrolling.getByRole('button', { name: 'Pause' }).waitFor()
  await page.evaluate(() => { window.__slow = 5000 })
  await button.click()
  await bar.waitFor()
  await scrolling.waitFor({ state: 'detached' })
  await button.click()
  await bar.getByRole('button', { name: 'Stop', exact: true }).click()
  await scrolling.getByRole('button', { name: 'Scroll' }).waitFor()
  assert.deepEqual(failures, [])
} finally {
  await browser.close()
}
