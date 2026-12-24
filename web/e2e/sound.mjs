// A book with sound (backlog B15.6): its recording read with the words marked, and the players in its pages.
// Requires a disposable Monterrey server whose library is make_fixtures.py's (accessibility.sh starts one).
//   node e2e/sound.mjs http://127.0.0.1:18084
// READING_TOOLS_USER and READING_TOOLS_PASSWORD sign in. CHROME names a browser.
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://127.0.0.1:18084'
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
try {
  const context = await browser.newContext({ viewport: { width: 700, height: 520 }, reducedMotion: 'reduce' })
  const signedIn = await context.request.post(`${base}/api/auth/login`, { headers: { 'X-Monterrey-CSRF': '1' }, data: {
    username: process.env.READING_TOOLS_USER ?? 'ada', password: process.env.READING_TOOLS_PASSWORD ?? 'a disposable password' } })
  assert.equal(signedIn.status(), 200)
  await context.addInitScript(() => {
    if (window.top !== window) return
    const Own = window.Audio
    window.__sounds = []
    window.Audio = class extends Own { constructor(...args) { super(...args); window.__sounds.push(this) } }
  })
  const { items } = await (await context.request.get(`${base}/api/books?limit=200`)).json()
  const id = items.find((book) => book.title === 'Sound and Film').id
  const page = await context.newPage()
  page.setDefaultTimeout(15_000)
  const failures = []
  page.on('pageerror', (error) => failures.push(error.message))
  const until = (check, arg) => page.waitForFunction(check, arg, { polling: 30 })
  const bar = page.getByRole('group', { name: 'Read aloud' })
  const button = page.getByRole('button', { name: 'Read aloud', exact: true })
  const open = async (chapter) => {
    await page.goto(`${base}/read/${id}?chapter=${chapter}`)
    await until(() => document.querySelector('[aria-label="Read aloud"]')?.disabled === false)
  }
  const now = () => page.evaluate(() => {
    const frames = [...document.querySelectorAll('[data-reader-surface] iframe')].filter((frame) => frame.style.visibility !== 'hidden')
    const words = frames.flatMap((frame) => [...frame.contentWindow.CSS.highlights.values()].flatMap((one) => [...one].map((range) => {
      const box = range.getBoundingClientRect()
      return { text: range.toString().replace(/\s+/g, ' ').trim(), seen: box.right > 0 && box.left < frame.contentWindow.innerWidth }
    })))
    const sound = window.__sounds.at(-1)
    return { words, time: sound?.currentTime, paused: sound?.paused, src: decodeURIComponent(sound?.src ?? '') }
  })

  // The first page has no recording: it starts with the chapter after it, and there's no voice to choose.
  await open('OEBPS/front.xhtml')
  await button.click()
  await bar.waitFor()
  await until(() => window.__sounds.at(-1)?.currentTime > 0.3)
  assert.equal(await bar.getByLabel('Voice').count(), 0)
  let at = await now()
  assert.match(at.src, /part1 read\.wav$/)
  assert.equal(at.words[0]?.text, 'The Bell Buoy')
  await bar.getByLabel('Speed').selectOption('2')
  // The words that are marked are the ones being played, on every page of the chapter.
  const seen = new Set()
  await bar.getByLabel('Sleep timer').selectOption('chapter')
  while (!(at = await now()).paused || seen.size < 2) {
    const clip = Math.floor(at.time / 1.3), within = at.time % 1.3
    if (at.words[0] && within > 0.4 && within < 1) {
      assert.ok(at.words[0].text.startsWith(clip ? `Sentence ${clip} of part 1` : 'The Bell Buoy'), `${at.time}: ${at.words[0].text}`)
      assert.ok(at.words[0].seen, `sentence ${clip} isn't on the page`)
      seen.add(clip)
    }
    await page.waitForTimeout(120)
  }
  assert.ok(seen.size > 20, `only ${seen.size} sentences were seen marked`)
  // Asked to stop with the chapter; going on starts the next one.
  await bar.getByRole('button', { name: 'Go on reading' }).click()
  await until(() => decodeURIComponent(window.__sounds.at(-1).src).includes('part2') && window.__sounds.at(-1).currentTime > 0.2)
  await bar.getByRole('button', { name: 'Next sentence' }).click()
  await until(() => window.__sounds.at(-1).currentTime > 1.4)
  assert.match((await now()).words[0].text, /^Sentence 1 of part 2/)
  await bar.getByRole('button', { name: 'Stop' }).click()
  await bar.waitFor({ state: 'detached' })
  assert.ok((await now()).paused)
  console.log(`ok   the recording: ${seen.size} sentences marked as they were played`)

  // Players in the page: with the session, and where the browser leaves it out (WebKit can).
  await page.setViewportSize({ width: 700, height: 1000 }) // all of them on one page
  for (const without of [false, true]) {
    if (without) await page.route(/\/pub\//, (route) => route.request().resourceType() === 'media'
      ? route.fulfill({ status: 401 }) : route.continue())
    await open('OEBPS/players.xhtml')
    const place = await page.locator('[data-page-announcement]').textContent()
    const frame = page.frameLocator('[data-reader-surface] iframe:not([style*="visibility: hidden"])').first()
    for (const name of ['sound', 'film']) {
      const player = frame.locator(`#${name}`)
      await until(([name]) => [...document.querySelectorAll('iframe')].some((f) => f.contentDocument?.getElementById(name)?.readyState >= 1), [name])
      const { height } = await player.boundingBox()
      await player.click({ position: { x: 30, y: height * (name === 'sound' ? 0.5 : 0.735) } }) // its own play button
      await until(([name]) => [...document.querySelectorAll('iframe')].some((f) => f.contentDocument?.getElementById(name)?.currentTime > 0.2), [name])
      assert.equal(await page.locator('[data-page-announcement]').textContent(), place, 'pressing play turned the page')
      if (name === 'sound') await player.evaluate((media) => media.pause())
    }
    // Space pauses the film rather than turning the page.
    const film = await frame.locator('#film').elementHandle()
    await film.focus()
    await page.keyboard.press('Space')
    await until((film) => film.paused, film)
    assert.equal(await page.locator('[data-page-announcement]').textContent(), place)
    await page.keyboard.press('Space')
    await until((film) => !film.paused, film)
    if (process.env.SHOT && !without) await page.screenshot({ path: process.env.SHOT })
    // Leaving the page stops it.
    await page.evaluate(() => document.activeElement?.blur())
    await page.locator('main').getByRole('button', { name: 'Next page' }).click()
    await until((film) => !film.isConnected || film.paused, film)
    console.log(`ok   sound and film in the page${without ? ', without a session of their own' : ''}`)
  }
  assert.deepEqual(failures, [])
} finally {
  await browser.close()
}
