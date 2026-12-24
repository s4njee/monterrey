// The library and the readers on phones and tablets (backlog B2.8): the app's tap zones, controls
// that hide, nothing wider than the screen, no accidental zoom or selection, and a turned device.
// Requires a disposable server whose library is make_fixtures.py's; tools/with-test-server.sh starts one:
//   tools/with-test-server.sh <server binary> node web/e2e/touch.mjs [screenshot folder]
// BROWSER=webkit uses Safari's engine; DEVICES="iPhone 15,Pixel 7" picks Playwright's profiles.
// TURN=slide or TURN=fade turns the pages that way (B3.12), and RULER=3 reads with the ruler (B3.11).
// Playwright's WebKit isn't Safari: its toolbars, safe areas and long press need a real device.
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { chromium, devices, webkit } from 'playwright-core'

const base = process.env.MONTERREY_TEST_SERVER ?? 'http://127.0.0.1:18084'
const username = process.env.MONTERREY_TEST_USER ?? 'ada'
const password = process.env.MONTERREY_TEST_PASSWORD ?? 'a disposable password'
const out = process.argv[2]
const engine = process.env.BROWSER ?? 'chromium'
const aids = { turn: process.env.TURN ?? 'none', ruler: Number(process.env.RULER ?? 0) }
const names = (process.env.DEVICES ?? 'iPhone 15,iPad Mini').split(',').map((name) => name.trim())
if (out) mkdirSync(out, { recursive: true })
const browser = await { chromium, webkit }[engine].launch(
  engine === 'chromium' && process.env.CHROME ? { executablePath: process.env.CHROME } : {})

const admin = await browser.newContext()
async function post(path, data) {
  const reply = await admin.request.post(base + path, { headers: { 'X-Monterrey-CSRF': '1' }, data })
  assert.ok(reply.ok() || reply.status() === 409, `${path}: ${reply.status()} ${await reply.text()}`)
}
await post('/api/auth/login', { username, password })

/** Books whose pages are turned: right to left or not, and what their picture is called. */
const pages = {
  layouts: [['كتاب تجريبي', true, 'arabic'], ['A Fox in the Grass', false, 'fixed-layout'], ['A Small Field Guide', false, 'pdf']],
  comics: [['Manga Fixture #1: Right to Left', true, 'manga'], ['Sample Series #1: The First One', false, 'comic']],
}

/** One flow on one device, in a window of its own, so that they can all run at once. */
async function run(name, flow) {
  const { defaultBrowserType: _, ...device } = devices[name] ?? assert.fail(`Playwright has no ${name}`)
  const context = await browser.newContext({ ...device, reducedMotion: aids.turn === 'none' ? 'reduce' : 'no-preference' })
  await context.addInitScript((aids) => localStorage.setItem('monterrey.reading-aids', JSON.stringify(aids)), aids)
  // What reached the page, for a tap that seems lost.
  await context.addInitScript(() => {
    const from = window === top ? 'page' : 'book'
    const list = (top.__touched ??= [])
    for (const type of ['touchstart', 'touchend', 'touchcancel', 'pointerdown', 'pointerup', 'pointercancel', 'mousedown', 'mouseup', 'click'])
      window.addEventListener(type, (e) => {
        list.push(`${Math.round(performance.timeOrigin + performance.now()) % 1e6} ${from} ${type} ${e.target?.nodeName} ` +
          `${[e.clientX ?? e.changedTouches?.[0]?.clientX, e.clientY ?? e.changedTouches?.[0]?.clientY].map(Math.round)}, scrolled ${Math.round(window.scrollY)}`)
        if (list.length > 40) list.shift()
      }, { capture: true, passive: true })
  })
  const page = await context.newPage()
  page.setDefaultTimeout(20_000)
  const errors = []
  page.on('pageerror', (error) => errors.push(error.stack ?? error.message))
  const label = `${engine}, ${name}, ${flow}`
  let step = 'signing in'
  const doing = (what) => { step = what }
  const shot = async (what) => {
    if (out) await page.screenshot({ path: join(out, `${engine}-${name}-${what}.png`.replace(/ /g, '-')) })
  }
  const settle = () => page.waitForTimeout(700)
  const size = () => page.viewportSize()
  /** Nothing is wider than the screen, nor zoomed in. */
  const fits = async () => {
    const found = await page.evaluate(() => ({
      wide: document.documentElement.scrollWidth - document.documentElement.clientWidth, zoom: window.visualViewport.scale,
    }))
    assert.ok(found.wide <= 0, `${found.wide} pixels wider than the screen`)
    assert.ok(Math.abs(found.zoom - 1) < 0.01, `zoomed to ${found.zoom}`)
  }
  try {
    // Each is a reader of its own: places and settings would reach the others.
    const reader = `${engine}-${name}-${flow}`.toLowerCase().replace(/\W+/g, '-')
    await post('/api/admin/users', { username: reader, password })

    await page.goto(base)
    for (const [field, value] of [['Username', reader], ['Password', password]]) {
      const input = page.getByLabel(field, { exact: true })
      await input.tap()
      await input.fill(value)
      // Safari zooms the page in on a field whose text is smaller than this.
      assert.ok(await input.evaluate((element) => parseFloat(getComputedStyle(element).fontSize)) >= 16, `${field} is too small`)
    }
    await page.keyboard.press('Enter')

    doing('looking through the library')
    await page.getByRole('heading', { name: 'Library' }).waitFor()
    await page.locator('img').first().waitFor()
    await fits()
    await shot('library')
    const { items } = await (await context.request.get(`${base}/api/books?limit=200`)).json()
    const read = async (title) => {
      doing(`opening ${title}`)
      const book = items.find((book) => book.title === title)
      assert.ok(book, `${title} is not in the library`)
      await page.goto(`${base}/read/${book.id}?restart=1`)
      await page.locator('input[aria-label="Go to page"]:enabled').waitFor()
      await settle()
      await fits()
    }
    if (flow === 'cover') {
      const printed = items.find((book) => book.title === 'Printed Pages')
      doing('opening a book from its cover')
      await page.goto(`${base}/?shelf=all`)
      const cover = page.locator(`a[href*="${printed.id}"]`).first()
      await cover.waitFor()
      await page.waitForLoadState('networkidle') // the shelf moves as its last parts arrive
      await cover.scrollIntoViewIfNeeded()
      await settle()
      const box = await cover.boundingBox()
      await cover.tap()
      await page.waitForURL((url) => url.pathname.includes(printed.id)).catch(async (error) => {
        console.log(`  the cover was at ${JSON.stringify(box)}, now ${JSON.stringify(await cover.boundingBox())}`)
        throw error
      })
      await page.getByRole('heading', { name: 'Printed Pages' }).first().waitFor()
      await fits()
      await shot('book')
      assert.deepEqual(errors, [])
      console.log(`ok   ${label}`)
      return true
    }

    const header = page.locator('header[data-reader-chrome]')
    const shown = async (yes, why) => {
      await page.waitForFunction((yes) =>
        (getComputedStyle(document.querySelector('header[data-reader-chrome]')).opacity === '1') === yes, yes)
        .catch(() => assert.fail(`the controls ${yes ? 'did not show' : 'did not hide'} ${why}`))
    }
    /** Taps the page this far across, from 0 to 1. */
    const tap = async (across) => {
      const box = await page.locator('[data-reader-surface]').boundingBox()
      await page.touchscreen.tap(box.x + box.width * across, box.y + box.height * 0.45)
      await settle()
    }
    /** The place once it's no longer `before`, or after a while if it stays. */
    const moved = async (before) => {
      let now = await place()
      for (let i = 0; i < 25 && now === before; i++) {
        await page.waitForTimeout(200)
        now = await place()
      }
      return now
    }
    const at = () => page.locator('input[aria-label="Go to page"]').inputValue().then(Number)
    /** The words or the page on the screen, which change with every turn. */
    const place = () => page.evaluate(() => {
      const slider = document.querySelector('input[aria-label="Go to page"]').value
      const frame = [...document.querySelectorAll('[data-reader-surface] iframe')].find((f) => getComputedStyle(f).visibility !== 'hidden')
      const doc = frame?.contentDocument
      if (!doc?.body || document.querySelector('[data-layout=fixed]')) return slider
      const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT), range = doc.createRange()
      let nodes = 0
      const width = frame.contentWindow.innerWidth, height = frame.contentWindow.innerHeight
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        nodes++
        if (!node.data.trim()) continue
        for (let i = 0; i < node.data.length; i += 5) {
          range.setStart(node, i)
          range.setEnd(node, i + 1)
          const box = range.getBoundingClientRect()
          if (box.width && box.left >= 0 && box.right <= width && box.top >= 0 && box.bottom <= height)
            return `${nodes}, ${i}: ${node.data.slice(i, i + 40)}`
        }
      }
      return slider
    })
    /** Taps turn the page as in the app: 30% on each side, and the controls in the middle. */
    const turns = async (rtl) => {
      doing(`${step}, then turning its pages`)
      const [ahead, behind] = rtl ? [0.05, 0.95] : [0.95, 0.05]
      const near = rtl ? 0.27 : 0.73 // just inside the zone
      const first = await place()
      // Where a key turns to: a tap goes no further, though Safari may give it to a button nearby too.
      await page.keyboard.press(rtl ? 'ArrowLeft' : 'ArrowRight')
      await settle()
      const next = await moved(first)
      await page.keyboard.press(rtl ? 'ArrowRight' : 'ArrowLeft')
      await settle()
      assert.equal(await moved(next), first, 'the keys did not turn on and back')
      await tap(ahead)
      const second = await moved(first)
      assert.equal(second, next, 'a tap at the far side did not turn one page')
      await tap(near)
      const third = await moved(second)
      assert.notEqual(third, second, 'a tap 27% from the side did not turn the page')
      await tap(1 - near)
      assert.equal(await moved(third), second, 'a tap 27% from the other side did not turn back')
      await tap(behind)
      assert.equal(await moved(second), first, 'a tap at the other side did not turn back')
      // A short book has said by now that it's at its end, and the controls stay while it asks.
      const later = page.getByRole('button', { name: 'Later', exact: true })
      if (await later.count()) await later.tap()
      await settle()
      for (const across of [0.36, 0.64]) {
        await tap(across)
        await shown(false, `after a tap ${across * 100}% across`)
        await tap(1 - across)
        await shown(true, 'after another')
      }
      assert.equal(await place(), first, 'a tap in the middle moved the place')
      await fits()
    }

    const swipes = async () => {
      if (engine !== 'chromium') return // Playwright can only drag a finger in Chrome
      doing('swiping')
      const finger = await context.newCDPSession(page)
      const swipe = async (from, to) => {
        const y = size().height / 2, touch = (type, x) =>
          finger.send('Input.dispatchTouchEvent', { type, touchPoints: x === undefined ? [] : [{ x, y }] })
        await touch('touchStart', from)
        for (let i = 1; i <= 5; i++) await touch('touchMove', from + (to - from) * i / 5)
        await touch('touchEnd')
        await settle()
      }
      await read('Sample Series #1: The First One')
      const before = await at()
      await swipe(size().width * 0.7, size().width * 0.3)
      assert.equal(await at(), before + 1)
      await swipe(size().width * 0.3, size().width * 0.7)
      assert.equal(await at(), before)
    }

    if (flow !== 'text') {
      for (const [title, rtl, picture] of pages[flow]) {
        await read(title)
        await turns(rtl)
        await shot(picture)
      }
      if (flow === 'comics') await swipes()
      assert.deepEqual(errors, [])
      console.log(`ok   ${label}`)
      return true
    }

    await read('Printed Pages')
    await turns(false)
    await shot('epub')

    doing('tapping twice quickly')
    const box = await page.locator('[data-reader-surface]').boundingBox()
    for (let i = 0; i < 2; i++) await page.touchscreen.tap(box.x + box.width / 2, box.y + box.height / 2)
    await settle()
    await fits()
    await shown(true, 'after two quick taps')

    doing('looking for buttons whose words a held finger would select')
    // Safari doesn't say "none" for what's inside, so this asks what a selection of the words would hold.
    const selectable = await page.evaluate(() => {
      const selection = getSelection()
      const held = [...document.querySelectorAll('[data-reader-chrome] button, [data-reader-chrome] h1')].map((element) => {
        selection.selectAllChildren(element)
        return selection.toString().trim()
      }).filter(Boolean)
      selection.removeAllRanges()
      return held
    })
    assert.deepEqual(selectable, [])

    doing('jumping from the contents')
    await page.getByRole('button', { name: 'Contents', exact: true }).tap()
    await page.getByRole('dialog', { name: 'Contents' }).getByRole('button', { name: '2 The Log' }).tap()
    await settle()
    assert.match(await place(), /The Log/)

    doing('changing the settings')
    await page.getByRole('button', { name: 'Reading settings' }).tap()
    const dialog = page.getByRole('dialog', { name: 'Reading settings' })
    await dialog.waitFor()
    await shot('settings')
    const sheet = await dialog.boundingBox()
    assert.ok(sheet.x >= 0 && sheet.x + sheet.width <= size().width && sheet.y >= 0 && sheet.y + sheet.height <= size().height + 1,
      `the settings leave the screen: ${JSON.stringify(sheet)}`)
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'detached' })

    doing('searching the book')
    await page.getByRole('button', { name: 'Search', exact: true }).tap()
    const search = page.getByRole('dialog', { name: 'Search in book' }).locator('input[type=search]')
    assert.ok(await search.evaluate((element) => parseFloat(getComputedStyle(element).fontSize)) >= 16, 'the search field is too small')
    await search.fill('Printed page 20')
    await page.keyboard.press('Enter')
    await page.getByRole('dialog').getByRole('button', { name: /Printed page 20/ }).first().tap()
    await settle()

    doing('turning the device')
    const found = () => page.evaluate(() => {
      for (const frame of document.querySelectorAll('[data-reader-surface] iframe')) {
        if (getComputedStyle(frame).visibility === 'hidden') continue
        const doc = frame.contentDocument, walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          const from = node.data.indexOf('Printed page 20')
          if (from < 0) continue
          const range = doc.createRange()
          range.setStart(node, from)
          range.setEnd(node, from + 1)
          const box = range.getBoundingClientRect()
          return box.left >= 0 && box.right <= frame.contentWindow.innerWidth
        }
      }
      return false
    })
    assert.ok(await found(), 'the found words are not on the screen')
    const { width, height } = size()
    for (const turned of [{ width: height, height: width }, { width, height }]) {
      await page.setViewportSize(turned)
      await settle()
      await settle()
      assert.ok(await found(), `the place moved at ${turned.width} × ${turned.height}`)
      await fits()
      const controls = await header.boundingBox()
      assert.ok(controls.x >= 0 && controls.x + controls.width <= turned.width, 'the controls leave the screen')
    }
    assert.deepEqual(errors, [])
    console.log(`ok   ${label}`)
    return true
  } catch (error) {
    console.log(`FAIL ${label}, ${step}\n${error.stack}\n${errors.join('\n')}`)
    console.log(`  at ${Date.now() % 1e6}, ${page.url().replace(base, '')}; last touches:\n  ${(await page.evaluate(() => window.__touched ?? []).catch(() => [])).join('\n  ')}`)
    await shot('FAIL').catch(() => {})
    return false
  } finally {
    await context.close()
  }
}

const results = []
for (const name of names) results.push(...await Promise.all(['cover', 'text', ...Object.keys(pages)].map((flow) => run(name, flow))))
await browser.close()
process.exit(results.every(Boolean) ? 0 : 1)
