// Epic 4 in the web reader: notes, the way back, printed pages, pictures, bookmarks and the footer.
// Requires a disposable Monterrey server whose library is make_fixtures.py's.
//   node e2e/reading-tools.mjs http://127.0.0.1:18084 [screenshot folder]
// READING_TOOLS_USER and READING_TOOLS_PASSWORD sign in; BROWSER=firefox|webkit picks another engine.
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { chromium, firefox, webkit } from 'playwright-core'

const base = process.argv[2] ?? 'http://127.0.0.1:18084'
const out = process.argv[3]
const username = process.env.READING_TOOLS_USER ?? 'ada'
const password = process.env.READING_TOOLS_PASSWORD ?? 'a disposable password'
const engine = process.env.BROWSER ?? 'chromium'
const browser = await { chromium, firefox, webkit }[engine].launch(
  engine === 'chromium' && process.env.CHROME ? { executablePath: process.env.CHROME } : {})
if (out) mkdirSync(out, { recursive: true })

const signIn = await browser.newContext()
const signedIn = await signIn.request.post(`${base}/api/auth/login`, { headers: { 'X-Monterrey-CSRF': '1' }, data: { username, password } })
assert.equal(signedIn.status(), 200, await signedIn.text())
const { items } = await (await signIn.request.get(`${base}/api/books?limit=200`)).json()
const storageState = await signIn.storageState()
const books = Object.fromEntries(items.map((book) => [book.title, book.id]))

/** Runs one check in a browser of its own, so that they can all run at once. */
async function check(name, title, run) {
  const context = await browser.newContext({ storageState, viewport: { width: 1200, height: 860 }, reducedMotion: 'reduce', deviceScaleFactor: out ? 2 : 1 })
  const page = await context.newPage()
  const errors = []
  page.on('pageerror', (error) => errors.push(error.stack ?? error.message))
  page.setDefaultTimeout(15_000)
  try {
    assert.ok(books[title], `${title} is not in the library`)
    // A fresh start whatever an earlier run left.
    for (const mark of await (await context.request.get(`${base}/api/books/${books[title]}/marks`)).json()) {
      if (!mark.value.deleted) await context.request.put(`${base}/api/books/${books[title]}/marks/${mark.id}`,
        { headers: { 'X-Monterrey-CSRF': '1' }, data: { kind: mark.value.kind, deleted: true, updatedAt: Date.now() } })
    }
    await page.goto(`${base}/read/${books[title]}?restart=1`)
    await page.locator('input[aria-label="Go to page"]:enabled, footer button[title="Go to page (G)"]').first().waitFor()
    await run(page, {
      shot: async (label) => { if (out) await page.screenshot({ path: join(out, `${engine}-${label}.png`) }) },
      button: (label, exact = true) => page.getByRole('button', { name: label, exact }),
      text: () => page.locator('[data-reader-surface] iframe:visible').first().contentFrame(),
      footer: page.locator('footer button[title="Go to page (G)"]'),
      back: page.locator('footer button[title="Back (Backspace)"]'),
      left: page.locator('footer button[title="Change what this shows"]'),
      context,
    })
    assert.deepEqual(errors, [])
    console.log(`ok   ${name}`)
    return true
  } catch (error) {
    console.log(`FAIL ${name}\n${error.stack}\n${errors.join('\n')}`)
    if (out) await page.screenshot({ path: join(out, `${engine}-FAIL-${name.replace(/\W+/g, '-')}.png`) }).catch(() => {})
    return false
  } finally {
    await context.close()
  }
}
const gone = (locator) => locator.waitFor({ state: 'detached' })
/** The screen a reader is on: a printed or numbered page can take several. */
const where = (page) => page.evaluate(() => [
  document.querySelector('footer button[title="Go to page (G)"]')?.innerText,
  ...[...document.querySelectorAll('[data-reader-surface] iframe')].filter((frame) => frame.style.visibility !== 'hidden')
    .map((frame) => [frame.src, Math.round(frame.contentWindow.scrollX)].join()),
].join(' '))
const settle = (page) => page.waitForTimeout(700)

const results = await Promise.all([
  check('notes open over the page, and links can be come back from', 'Notes and Links', async (page, t) => {
    const note = page.getByRole('dialog', { name: 'Note' })
    await t.text().locator('#r1').click()
    await note.waitFor()
    assert.equal((await note.getByRole('group').innerText()).trim(), 'The old harbour, that is.')
    await t.shot('note')
    await page.keyboard.press('Escape')
    await gone(note)
    assert.equal(await t.back.count(), 0, 'closing a note is not a jump')

    await t.text().locator('#r2').click()
    await note.waitFor()
    assert.equal((await note.getByRole('group').innerText()).trim(), 'Rebuilt in 1874.')
    await note.getByRole('button', { name: 'Go to note' }).click()
    await t.text().getByText('Never found.').waitFor()
    await t.back.waitFor()
    await settle(page)
    assert.match(await t.back.innerText(), /Back to page 1/)
    await t.back.click()
    await t.text().locator('#r1').waitFor()
    await gone(t.back)

    // Two jumps, two ways back. A marker's place in the text decides where the link leads.
    await t.text().getByText('see the next chapter').click()
    await t.text().getByRole('heading', { name: 'The lamp' }).waitFor()
    await settle(page)
    await t.button('Contents').click()
    await page.getByRole('dialog', { name: 'Contents' }).getByRole('button', { name: 'Notes', exact: true }).click()
    await t.text().getByText('Never found.').waitFor()
    await settle(page)
    await t.shot('back')
    await page.keyboard.press('Backspace')
    await t.text().getByRole('heading', { name: 'The lamp' }).waitFor()
    await settle(page)
    await page.keyboard.press('Backspace')
    await t.text().locator('#r1').waitFor()
    await gone(t.back)

    // A link out of the book leaves the reader where it is.
    await t.text().getByText('a page on the web').click()
    await settle(page)
    assert.equal(await t.back.count(), 0)
    assert.ok(page.url().startsWith(base))
    // With the keyboard.
    await t.text().locator('#r1').focus()
    await page.keyboard.press('Enter')
    await note.waitFor()
    await page.mouse.click(5, 300)
    await gone(note)
  }),

  check('a picture opens full screen with zoom', 'Notes and Links', async (page, t) => {
    await t.text().locator('figure img').click()
    const viewer = page.getByRole('dialog', { name: 'Figure 1. The chart of the harbour.' })
    await viewer.waitFor()
    const stage = viewer.locator('[data-zoom]')
    const zoom = async () => Number(await stage.getAttribute('data-zoom'))
    await viewer.getByRole('img').evaluate((image) => image.decode())
    await t.shot('picture')
    await page.mouse.dblclick(700, 400)
    assert.equal(await zoom(), 2.5)
    const place = () => viewer.getByRole('img').evaluate((image) => image.getBoundingClientRect().x)
    const before = await place()
    await page.mouse.move(600, 400)
    await page.mouse.down()
    await page.mouse.move(680, 400, { steps: 4 })
    await page.mouse.up()
    assert.equal(Math.round(await place() - before), 80)
    await page.mouse.wheel(0, 2000)
    assert.equal(await zoom(), 1)
    await page.keyboard.press('+')
    assert.ok(await zoom() > 1.3)
    await page.keyboard.press('0')
    await page.keyboard.press('Escape')
    await gone(viewer)
    // A click beside the picture turns pages as before.
    assert.match(await t.footer.innerText(), /^Page 1/)
  }),

  check('a drawing in the text opens like any picture', 'Textbook Features', async (page, t) => {
    await t.text().locator('figure svg').click()
    const viewer = page.getByRole('dialog', { name: 'Figure 1.2 An SVG diagram.' })
    await viewer.waitFor()
    assert.ok(await viewer.getByRole('img').evaluate((image) => image.decode().then(() => image.naturalWidth)) > 1000)
    await t.shot('drawing')
    await page.keyboard.press('Escape')
    await gone(viewer)
  }),

  check('the text size changes with Ctrl and + or −, and the page stays', 'Sections in One File', async (page, t) => {
    const said = (text) => page.locator('p[role=status]').getByText(text, { exact: true }).waitFor()
    const zoom = () => t.text().locator('body').evaluate((body) => Number(getComputedStyle(body).zoom))
    await page.keyboard.press('Control+0')
    await settle(page)
    for (let i = 0; i < 4; i++) { await page.keyboard.press('ArrowRight'); await settle(page) }
    // The first words on the page are still on it at another size.
    const words = () => t.text().locator('body').evaluate((body) => {
      const found = [...body.querySelectorAll('p, h1, h2')].find((p) => {
        const box = p.getClientRects()[0]
        return box && box.left >= 0 && box.left < innerWidth && box.top >= 0 && box.top < innerHeight
      })
      return found?.textContent.slice(0, 60)
    })
    const shown = (text) => t.text().locator('body').evaluate((body, text) => [...body.querySelectorAll('p, h1, h2')]
      .some((p) => p.textContent.startsWith(text) && [...p.getClientRects()].some((box) => box.right > 0 && box.left < innerWidth)), text)
    const first = await words(), usual = await zoom()
    await page.keyboard.press('Control+=')
    await said('Text size 6 of 11')
    await settle(page)
    assert.ok(await zoom() > usual)
    assert.ok(await shown(first), first)
    await page.keyboard.press('Control+-')
    await page.keyboard.press('Control+-')
    await said('Text size 4 of 11')
    await settle(page)
    assert.ok(await zoom() < usual)
    assert.ok(await shown(first), first)
    await page.keyboard.press('Control+0')
    await said('Text size as in your browser')
    await settle(page)
    assert.equal(await zoom(), usual)
  }),

  check('printed page numbers in an EPUB', 'Printed Pages', async (page, t) => {
    await page.waitForFunction(() => /Page xi/.test(document.querySelector('footer')?.innerText ?? ''))
    await t.footer.click()
    const dialog = page.getByRole('dialog', { name: 'Go to page' })
    await dialog.getByText('Pages xi to 24, as printed.').waitFor()
    await dialog.getByRole('textbox').fill('99')
    await dialog.getByRole('button', { name: 'Go' }).click()
    await dialog.getByRole('alert').waitFor()
    for (const number of ['17', '24', 'xii', '5']) {
      if (!await dialog.count()) await page.keyboard.press('g')
      await dialog.getByRole('textbox').fill(number)
      await dialog.getByRole('button', { name: 'Go' }).click()
      await gone(dialog)
      await settle(page)
      // The footer says what is on the screen, and that has the page's start on it.
      const label = (await t.footer.innerText()).match(/^Page (\S+) · \d+ of \d+$/)?.[1]
      const [from, to = from] = label.split('–')
      const at = (value) => ({ xi: -1, xii: 0 })[value] ?? Number(value)
      assert.ok(at(from) <= at(number) && at(number) <= at(to), `asked for ${number}, footer says ${label}`)
      const visible = await t.text().getByText(`Printed page ${number} starts here.`).evaluate((node) => {
        const range = document.createRange()
        const text = [...node.childNodes].find((child) => child.nodeType === 3 && child.data.includes('starts here'))
        range.setStart(text, text.data.indexOf('Printed page'))
        range.setEnd(text, text.data.indexOf('starts here'))
        const box = range.getClientRects()[0]
        return box.left >= 0 && box.right <= innerWidth && box.top >= 0 && box.bottom <= innerHeight
      })
      assert.ok(visible, `page ${number} is not on the screen`)
    }
    assert.match(await t.back.innerText(), /Back to page xii?/)
    await t.shot('printed')
    // A reflow keeps the place, and so the number.
    const pages = async () => (await t.footer.innerText()).match(/^Page (\d+)(?:–(\d+))? /).slice(1).map((n) => n && Number(n))
    const [first, last = first] = await pages()
    await t.button('Reading settings').click()
    await page.getByRole('complementary', { name: 'Reading settings' }).waitFor()
    await settle(page)
    const [from, to = from] = await pages()
    assert.ok(from <= last && to >= first, `pages ${first} to ${last} became ${from} to ${to}`)
  }),

  check('printed page numbers in a PDF', 'Page Labels', async (page, t) => {
    await page.waitForFunction(() => /^Page i · 1 of 12/m.test(document.querySelector('footer')?.innerText ?? ''))
    await page.keyboard.press('g')
    const dialog = page.getByRole('dialog', { name: 'Go to page' })
    await dialog.getByText('Pages i to 8, as printed.').waitFor()
    await dialog.getByRole('textbox').fill('3')
    await page.keyboard.press('Enter')
    await page.getByText('Page 3 · 7 of 12').waitFor()
    assert.match(await t.back.innerText(), /Back to page i$/)
    await t.button('Contents').click()
    await page.getByRole('dialog', { name: 'Contents' }).getByText('Page i · 4 pp.').waitFor()
    await t.shot('pdf-contents')
    await page.getByRole('dialog', { name: 'Contents' }).getByRole('button', { name: /Chapter 1/ }).first().click()
    await page.getByText('Page 1 · 5 of 12').waitFor()
    await t.back.click()
    await page.getByText('Page 3 · 7 of 12').waitFor()
    await t.back.click()
    await page.getByText('Page i · 1 of 12').waitFor()
    await gone(t.back)
  }),

  ...['Printed Pages', 'A Small Field Guide', 'Sample Series #2', 'A Fox in the Grass'].map((title) =>
    check(`bookmarks and page notes in ${title}`, title, async (page, t) => {
      const corner = page.locator('[data-reader-surface] button[title^="This page"]')
      await settle(page)
      assert.equal(await corner.count(), 0)
      await page.keyboard.press('b')
      const dialog = page.getByRole('dialog', { name: 'Bookmarks and page notes' })
      await dialog.getByRole('button', { name: 'Add bookmark' }).click()
      await dialog.getByRole('list', { name: 'Bookmarks' }).getByRole('listitem').waitFor()
      await dialog.getByRole('button', { name: /^Rename bookmark/ }).click()
      await dialog.getByRole('textbox', { name: 'Name' }).fill('Where it starts')
      await page.keyboard.press('Enter')
      await dialog.getByRole('button', { name: 'Where it starts' }).first().waitFor()
      await page.keyboard.press('Escape')
      await corner.waitFor()
      assert.equal(await corner.getAttribute('title'), 'This page is bookmarked')

      // Elsewhere there is no sign, until a note is put there.
      await page.keyboard.press('PageDown')
      await gone(corner)
      await settle(page)
      await page.keyboard.press('b')
      await dialog.getByRole('button', { name: 'Add page note' }).click()
      await dialog.getByRole('textbox', { name: 'Page note' }).fill('Compare with the map')
      await dialog.getByRole('button', { name: 'Save' }).click()
      await dialog.getByRole('button', { name: /^Compare with the map/ }).waitFor()
      await t.shot(`marks-${title.replace(/\W+/g, '-')}`)
      // Back to the bookmark, by its name.
      await dialog.getByRole('button', { name: /^Where it starts/ }).click()
      await gone(dialog)
      await page.locator('button[title="This page is bookmarked"]').waitFor()
      await t.back.waitFor()
      await t.shot(`corner-${title.replace(/\W+/g, '-')}`)

      // Both are still there after opening the book again, at another size.
      await page.setViewportSize({ width: 900, height: 700 })
      await page.reload()
      await corner.waitFor()
      await corner.click()
      await dialog.getByRole('button', { name: 'Remove bookmark', exact: true }).click()
      await dialog.getByText('Bookmark removed.').waitFor()
      await dialog.getByRole('button', { name: /^Remove page note/ }).click()
      await dialog.getByText('No bookmarks or page notes yet.').waitFor()
      await page.keyboard.press('Escape')
      await gone(corner)
    })),

  check('the footer is chosen by tapping it', 'Printed Pages', async (page, t) => {
    const seen = []
    await settle(page)
    for (let i = 0; i < 5; i++) {
      seen.push((await t.left.innerText()).replace(/\d+/g, 'N'))
      await t.left.click()
    }
    assert.deepEqual(seen, ['N min left in chapter', 'N min left in book', 'N%', '', 'N pages left'])
    await t.left.click()
    await t.left.click()
    await page.reload()
    await t.left.waitFor()
    assert.match(await t.left.innerText(), /%$/)
    await page.goto(`${base}/read/${books['Sample Series #2']}`)
    await t.left.waitFor()
    assert.match(await t.left.innerText(), /%$/)
    await page.goto(`${base}/read/${books['Printed Pages']}`)
    await t.button('Contents').click()
    const contents = page.getByRole('dialog', { name: 'Contents' })
    assert.match(await contents.innerText(), /2 The Log\s+Page 3 · \d+ min/)
    await t.shot('contents')
  }),

  check('settings for one book stay with it, on another device too', 'Printed Pages', async (page, t) => {
    const forget = async () => {
      const own = await (await t.context.request.get(`${base}/api/me/items?kind=reading`)).json()
      for (const { id } of own) await t.context.request.put(`${base}/api/me/items/reading/${id}`,
        { headers: { 'X-Monterrey-CSRF': '1' }, data: { deleted: true, updatedAt: Date.now() } })
    }
    await forget()
    try {
      const size = (of) => of.getByRole('group', { name: /^Text size/ })
      const own = (of) => of.getByRole('switch', { name: 'Use for this book only' })
      await settle(page)
      await t.button('Reading settings').click()
      const usual = await size(page).getAttribute('aria-label')
      await own(page).check()
      const saved = page.waitForResponse((r) => r.url().includes('/api/me/items/reading/') && r.request().postData()?.includes('textSize'))
      await t.button('Larger text').click()
      await saved
      const larger = await size(page).getAttribute('aria-label')
      assert.notEqual(larger, usual)
      await t.shot('book-only')

      // Another browser of the same reader, with nothing kept.
      const other = await browser.newContext({ storageState, viewport: { width: 1200, height: 860 } })
      const elsewhere = await other.newPage()
      elsewhere.setDefaultTimeout(15_000)
      await elsewhere.goto(`${base}/read/${books['Printed Pages']}`)
      await elsewhere.getByRole('button', { name: 'Reading settings', exact: true }).click()
      await elsewhere.getByRole('group', { name: larger, exact: true }).waitFor()
      assert.equal(await own(elsewhere).isChecked(), true)
      const another = Object.keys(books).find((title) => title.startsWith('Sample') === false && title !== 'Printed Pages')
      await elsewhere.goto(`${base}/read/${books[another]}`)
      await elsewhere.getByRole('button', { name: 'Reading settings', exact: true }).click()
      assert.equal(await own(elsewhere).isChecked(), false)
      await other.close()

      await t.button('Reset to your settings').click()
      await page.getByRole('group', { name: usual, exact: true }).waitFor()
      await own(page).uncheck()
      await t.button('Reset to defaults').waitFor()
    } finally { await forget() }
  }),

  check('the ruler moves by line and turns the page at its end', 'Sections in One File', async (page, t) => {
    await t.button('Reading settings').click()
    await page.locator('select[data-setting="ruler"]').selectOption('3')
    await page.keyboard.press('Escape')
    await settle(page)
    const band = () => t.text().locator('[data-reading-ruler]').evaluate((element) => {
      const box = element.getBoundingClientRect()
      return [box.left, box.top].map(Math.round).join()
    })
    const first = await band()
    await page.keyboard.press('ArrowDown')
    const second = await band()
    assert.notEqual(second, first)
    await t.shot('ruler')
    await page.keyboard.press('ArrowUp')
    assert.equal(await band(), first)
    const screen = await where(page)
    for (let i = 0; i < 60 && await where(page) === screen; i++) {
      await page.keyboard.press('ArrowDown')
      await page.waitForTimeout(100)
    }
    assert.notEqual(await where(page), screen)
    // Back past the first line: the page before, at its last lines.
    await settle(page)
    const start = await band()
    await page.keyboard.press('ArrowUp')
    await settle(page)
    assert.notEqual(await band(), start)
    assert.equal(await where(page), screen)
  }),

  ...[['a scrolled book', 'Textbook Features'], ['a comic', 'Sample Series #2']].map(([what, title]) =>
    check(`${what} scrolls by itself`, title, async (page, t) => {
      await page.evaluate(() => localStorage.setItem('monterrey.reading-aids', '{"scroll":true,"speed":9}'))
      await page.reload()
      await t.button('Reading settings').click()
      const scroll = page.getByRole('radio', { name: 'Scroll', exact: true })
      const book = await scroll.count() > 0
      // For this book only: the other checks read the same reader's settings.
      if (book) await page.getByRole('switch', { name: 'Use for this book only' }).check()
      if (book) await scroll.click()
      else await page.locator('select:has(option[value="scroll"])').selectOption('scroll')
      await page.keyboard.press('Escape')
      const bar = page.getByRole('group', { name: 'Automatic scrolling' })
      await bar.waitFor()
      await settle(page)
      const top = () => page.evaluate(() => {
        const tops = [...document.querySelectorAll('[data-reader-surface], [data-reader-surface] *')].map((e) => e.scrollTop)
        for (const frame of document.querySelectorAll('[data-reader-surface] iframe')) {
          if (frame.style.visibility !== 'hidden') tops.push(frame.contentDocument?.scrollingElement?.scrollTop ?? 0)
        }
        return Math.max(...tops)
      })
      const before = await top()
      await page.evaluate(() => document.activeElement?.blur()) // the settings button
      await page.keyboard.press(' ')
      await bar.getByRole('button', { name: 'Pause' }).waitFor()
      await page.waitForTimeout(1000)
      const after = await top()
      assert.ok(after - before > 40 && after - before < 260, `${before} to ${after}`)
      await t.shot(`auto-scroll-${title.replace(/\W+/g, '-')}`)
      await bar.getByRole('button', { name: 'Pause' }).click()
      await page.waitForTimeout(100)
      const paused = await top()
      await page.waitForTimeout(300)
      assert.equal(await top(), paused)
      await bar.getByRole('button', { name: 'Faster' }).click()
      assert.equal(await bar.getByRole('button', { name: 'Faster' }).isDisabled(), true)
      if (!book) return
      await t.button('Reading settings').click()
      const given = page.waitForResponse((r) => r.url().includes('/api/me/items/reading/') && r.request().postData()?.includes('"deleted":true'))
      await page.getByRole('switch', { name: 'Use for this book only' }).uncheck()
      await given
    })),

  ...['Sections in One File', 'Sample Series #2', 'A Small Field Guide'].map((title) =>
    check(`${title} turns with a slide or a soft fade`, title, async (page, t) => {
      const turned = async () => {
        await page.evaluate(() => {
          window.steps = []
          const animate = Element.prototype.animate
          Element.prototype.animate = function (steps, ...rest) {
            window.steps.push(steps.some((step) => step.transform?.startsWith('translate')) ? 'slide' : 'fade')
            return animate.call(this, steps, ...rest)
          }
        })
        const screen = await where(page)
        await page.keyboard.press('ArrowRight')
        for (let i = 0; i < 40 && await where(page) === screen; i++) await page.waitForTimeout(50)
        assert.notEqual(await where(page), screen)
        await page.waitForTimeout(400)
        return page.evaluate(() => window.steps)
      }
      for (const [motion, turn, seen] of [
        ['no-preference', 'none', []], ['no-preference', 'slide', ['slide', 'slide']],
        ['reduce', 'slide', []], ['reduce', 'fade', ['fade', 'fade']],
      ]) {
        await page.emulateMedia({ reducedMotion: motion })
        await page.evaluate((turn) => localStorage.setItem('monterrey.reading-aids', JSON.stringify({ turn })), turn)
        await page.goto(`${base}/read/${books[title]}?restart=1`)
        await t.footer.waitFor()
        await settle(page)
        assert.deepEqual(await turned(), seen, `${turn}, ${motion}`)
      }
    })),
])
await browser.close()
if (results.includes(false)) process.exit(1)
