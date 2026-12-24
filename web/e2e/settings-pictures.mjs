// Pictures of every reading setting (backlog B2.6): reference books at three text sizes, in every
// bundled font, with three margins, on a light and a dark page, compared with approved pictures.
// Requires a disposable server whose library is make_fixtures.py's; tools/with-test-server.sh starts one:
//   tools/with-test-server.sh <server binary> node web/e2e/settings-pictures.mjs [folder for what differs]
// APPROVE=1 saves what it sees as the approved pictures, in web/e2e/pictures. Look at them before a commit.
//
// The approved pictures are from Playwright's own headless Chromium, which CI installs; another
// browser, even a whole Chrome, draws text differently. Each is a sheet of six columns, light then dark with the margins side by side,
// and a row for each text size, at half the size. Only books whose every letter is in the bundled
// fonts take part: the others borrow the computer's own. "System" and "Book's own" are left out too.
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright-core'

const base = process.env.MONTERREY_TEST_SERVER ?? 'http://127.0.0.1:18084'
const username = process.env.MONTERREY_TEST_USER ?? 'ada'
const password = process.env.MONTERREY_TEST_PASSWORD ?? 'a disposable password'
const approve = process.env.APPROVE === '1'
const out = process.argv[2]
const approved = fileURLToPath(new URL('pictures/', import.meta.url))

const sizes = [2, 4, 8] // steps of design/reading-settings.json: 15.5, 19 and 29 px
const margins = ['minimal', 'narrow', 'wide']
const themes = ['paper', 'night']
const latin = ['literata', 'newsreader', 'sourceSerif', 'atkinson']
/** A chapter of each book, and the fonts that hold all of its letters. */
const books = [
  { name: 'poetry', title: 'Lines and Stanzas', chapter: 'OEBPS/whitman.xhtml', fonts: latin },
  { name: 'textbook', title: 'Textbook Features', chapter: 'OEBPS/tables.xhtml', fonts: latin },
  { name: 'russian', title: 'Ἑλληνικά и кириллица', chapter: 'OEBPS/tolstoy.xhtml', fonts: ['literata', 'sourceSerif'] },
  { name: 'greek', title: 'Ἑλληνικά и кириллица', chapter: 'OEBPS/homer.xhtml', fonts: ['literata'] },
]
const viewport = { width: 800, height: 640 } // wide enough for each margin to look different
const workers = 4
/** How much a pixel may differ, of 255, and how many in a thousand may differ more. */
const tolerance = 48, allowed = 2

// CHROME has to be a chrome-headless-shell here. Hinting would follow each machine's font settings.
const browser = await chromium.launch({
  args: ['--font-render-hinting=none'], ...process.env.CHROME && { executablePath: process.env.CHROME },
})
const headers = { 'X-Monterrey-CSRF': '1' }
const admin = await browser.newContext()
const signIn = async (context, name) => {
  const reply = await context.request.post(`${base}/api/auth/login`, { headers, data: { username: name, password } })
  assert.ok(reply.ok(), await reply.text())
}
await signIn(admin, username)
const { items } = await (await admin.request.get(`${base}/api/books?limit=200`)).json()

const jobs = books.flatMap(({ fonts, ...book }) => fonts.map((font) => ({ ...book, font })))
let failed = 0

/** Reads as somebody of its own, whose settings reach no other worker. */
async function work(number) {
  const reader = `pictures-${number}`
  const made = await admin.request.post(`${base}/api/admin/users`, { headers, data: { username: reader, password } })
  assert.ok(made.ok() || made.status() === 409, await made.text())
  const context = await browser.newContext({ viewport, deviceScaleFactor: 1, reducedMotion: 'reduce' })
  await signIn(context, reader)
  const page = await context.newPage()
  page.setDefaultTimeout(20_000)
  const canvas = await context.newPage() // puts the sheets together
  for (let job = jobs.shift(); job; job = jobs.shift()) {
    const name = `${job.name}-${job.font}`
    const id = items.find((book) => book.title === job.title)?.id
    assert.ok(id, `${job.title} is not in the library`)
    const shots = []
    for (const textSize of sizes) for (const pageTheme of themes) for (const margin of margins) {
      const saved = await context.request.put(`${base}/api/me/settings`, {
        headers, data: { settings: { font: job.font, textSize, pageTheme, margins: margin }, version: 2, updatedAt: Date.now() },
      })
      assert.ok(saved.ok(), await saved.text())
      if (!shots.length) {
        await page.goto(`${base}/read/${id}?chapter=${job.chapter}`)
        await page.locator('input[aria-label="Go to page"]:enabled').waitFor()
      } else {
        // An open book takes up settings changed elsewhere when its window is looked at again.
        const read = page.waitForResponse((reply) => reply.url().endsWith('/api/me/settings') && reply.request().method() === 'GET')
        await page.evaluate(() => window.dispatchEvent(new Event('focus')))
        await read
        await page.waitForTimeout(150)
      }
      await still(page)
      shots.push((await page.locator('[data-reader-surface]').screenshot({ animations: 'disabled' })).toString('base64'))
    }
    const file = join(approved, `${name}.webp`)
    const before = !approve && existsSync(file) ? readFileSync(file).toString('base64') : undefined
    const { sheet, difference, worst } = await canvas.evaluate(compare, { shots, columns: margins.length * themes.length, before, tolerance })
    const save = (folder, label, data) => {
      mkdirSync(folder, { recursive: true })
      writeFileSync(join(folder, label), Buffer.from(data, 'base64'))
    }
    if (approve) {
      save(approved, `${name}.webp`, sheet)
      console.log(`saved ${name}`)
    } else if (!before || worst > allowed) {
      failed++
      console.log(`FAIL ${name}: ${before ? `${worst.toFixed(1)} pixels in a thousand differ in one of its pictures` : 'there is no approved picture'}`)
      if (out) {
        save(out, `${name}-now.webp`, sheet)
        if (difference) save(out, `${name}-difference.webp`, difference)
      }
    } else console.log(`ok   ${name} (${worst.toFixed(2)} in a thousand)`)
  }
  await context.close()
}

/** Waits until the page has its fonts and looks the same three times running. */
async function still(page) {
  await page.evaluate(async () => {
    const frame = () => [...document.querySelectorAll('[data-reader-surface] iframe')].find((f) => getComputedStyle(f).visibility !== 'hidden')
    let last = '', same = 0
    for (let i = 0; i < 100 && same < 3; i++) {
      const doc = frame()?.contentDocument
      await doc?.fonts.ready
      const root = doc?.documentElement
      const now = root ? [root.style.cssText, root.scrollWidth, frame().contentWindow.innerWidth, doc.fonts.status,
        ...[...doc.querySelectorAll('h1, p, td')].slice(0, 40).map((e) => { const r = e.getBoundingClientRect(); return `${r.x} ${r.y} ${r.width} ${r.height}` })].join() : ''
      same = now && now === last ? same + 1 : 0
      last = now
      await new Promise((done) => setTimeout(done, 60))
    }
  })
}

/** In the page: lays the shots out at half their size, and counts the pixels that differ from before in each. */
async function compare({ shots, columns, before, tolerance }) {
  const load = async (data, type) => createImageBitmap(await (await fetch(`data:image/${type};base64,${data}`)).blob())
  const images = await Promise.all(shots.map((shot) => load(shot, 'png')))
  const width = Math.floor(images[0].width / 2), height = Math.floor(images[0].height / 2)
  const draw = () => {
    const canvas = new OffscreenCanvas(width * columns, height * Math.ceil(images.length / columns))
    return { canvas, context: canvas.getContext('2d', { willReadFrequently: true }) }
  }
  const text = async (canvas) => {
    const bytes = new Uint8Array(await (await canvas.convertToBlob({ type: 'image/webp', quality: 0.8 })).arrayBuffer())
    let binary = ''
    for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...bytes.subarray(i, i + 8192))
    return btoa(binary)
  }
  const now = draw()
  now.context.imageSmoothingQuality = 'high'
  images.forEach((image, i) => now.context.drawImage(image, (i % columns) * width, Math.floor(i / columns) * height, width, height))
  const sheet = await text(now.canvas)
  if (!before) return { sheet, worst: 1000 }

  const old = await load(before, 'webp')
  if (old.width !== now.canvas.width || old.height !== now.canvas.height) return { sheet, worst: 1000 }
  const was = draw()
  was.context.drawImage(old, 0, 0)
  // Both as they are after saving, so that saving's own losses don't count.
  now.context.drawImage(await load(sheet, 'webp'), 0, 0)
  const size = [0, 0, now.canvas.width, now.canvas.height]
  const a = now.context.getImageData(...size), b = was.context.getImageData(...size)
  const counts = images.map(() => 0)
  for (let i = 0; i < a.data.length; i += 4) {
    const off = Math.max(...[0, 1, 2].map((c) => Math.abs(a.data[i + c] - b.data[i + c])))
    if (off > tolerance) {
      const x = i / 4 % size[2], y = Math.floor(i / 4 / size[2])
      counts[Math.floor(y / height) * columns + Math.floor(x / width)]++
      a.data.set([255, 0, 0, 255], i)
    }
  }
  now.context.putImageData(a, 0, 0)
  return { sheet, difference: await text(now.canvas), worst: Math.max(...counts) * 1000 / (width * height) }
}

await Promise.all(Array.from({ length: workers }, (_, i) => work(i + 1)))
await browser.close()
if (failed) console.log(`${failed} differ. If the change is meant, run this again with APPROVE=1 and look at web/e2e/pictures.`)
process.exit(failed ? 1 : 0)
