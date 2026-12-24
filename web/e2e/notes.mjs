// The Notes page (B7.1): highlights made in the reader, filters, the way back to the passage, and Export all.
// Requires a disposable Monterrey server whose library is make_fixtures.py's.
//   node e2e/notes.mjs http://127.0.0.1:18084 [screenshot folder]
// READING_TOOLS_USER and READING_TOOLS_PASSWORD sign in.
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://127.0.0.1:18084'
const out = process.argv[3]
if (out) mkdirSync(out, { recursive: true })
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
const context = await browser.newContext({ viewport: { width: 1200, height: 860 }, reducedMotion: 'reduce', deviceScaleFactor: out ? 2 : 1 })
const csrf = { 'X-Monterrey-CSRF': '1' }
const signedIn = await context.request.post(`${base}/api/auth/login`, { headers: csrf, data: {
  username: process.env.READING_TOOLS_USER ?? 'ada', password: process.env.READING_TOOLS_PASSWORD ?? 'a disposable password' } })
assert.equal(signedIn.status(), 200)
const { items } = await (await context.request.get(`${base}/api/books?limit=200`)).json()
const books = Object.fromEntries(items.map((book) => [book.title, book.id]))
const page = await context.newPage()
page.setDefaultTimeout(15_000)
const errors = []
page.on('pageerror', (error) => errors.push(error.message))
const shot = async (name) => { if (out) await page.screenshot({ path: join(out, `${name}.png`) }) }

// A fresh start whatever an earlier run left.
for (const book of (await (await context.request.get(`${base}/api/notes`)).json()).books) {
  for (const kind of ['highlights', 'marks']) for (const { id, value } of book[kind]) {
    const gone = await context.request.put(`${base}/api/books/${book.id}/${kind}/${id}`,
      { headers: csrf, data: { ...(kind === 'marks' ? { kind: value.kind } : {}), deleted: true, updatedAt: Date.now() } })
    assert.ok(gone.ok(), await gone.text())
  }
}
await context.request.put(`${base}/api/me/items/colors/names`, { headers: csrf, data: { deleted: true, updatedAt: Date.now() } })
await page.goto(`${base}/notes`)
await page.getByText('Highlights and notes from every book show here.').waitFor()

// Words in an EPUB, dragged over; and in a PDF.
await page.goto(`${base}/read/${books['Notes and Links']}?restart=1`)
const frame = page.locator('[data-reader-surface] iframe:visible').first().contentFrame()
const words = await frame.locator('p').first().evaluate((node) => {
  const text = document.createTreeWalker(node, NodeFilter.SHOW_TEXT).nextNode()
  const range = document.createRange()
  range.setStart(text, 0)
  range.setEnd(text, Math.min(text.data.length, 20))
  const box = range.getClientRects()[0], at = frameElement.getBoundingClientRect(), scale = at.width / innerWidth
  return { x: at.x + box.x * scale, y: at.y + (box.y + box.height / 2) * scale, right: at.x + box.right * scale }
})
await page.waitForTimeout(700)
await page.mouse.move(words.x + 1, words.y)
await page.mouse.down()
await page.mouse.move(words.right, words.y, { steps: 6 })
await page.mouse.up()
await shot('epub-selection')
await page.getByRole('button', { name: 'Highlight', exact: true }).click()
await page.waitForTimeout(500)
const put = async (title, kind, id, data) => {
  const saved = await context.request.put(`${base}/api/books/${books[title]}/${kind}/${id}`, { headers: csrf, data: { updatedAt: Date.now(), ...data } })
  assert.ok(saved.ok(), await saved.text())
}
await put('A Small Field Guide', 'highlights', 'e2e-pdf', { color: 'sage', note: '', locator: {
  href: 'publication.pdf', type: 'application/pdf', locations: { position: 1, fragments: ['page=1'], rects: [[0.37, 0.33, 0.78, 0.4]] }, text: { highlight: 'Field Guide' } } })
await put('Sample Series #2', 'marks', 'e2e-comic', { kind: 'pageNote', note: 'Look at the sky here', tags: ['nature'], createdAt: Date.now(),
  locator: { href: '2', type: 'image/png', locations: { position: 2 } } })

await page.goto(base)
await page.getByRole('link', { name: 'Notes', exact: true }).click()
await page.getByText('Field Guide', { exact: true }).waitFor()
assert.equal(await page.getByRole('region').count(), 3)
await page.getByRole('region', { name: 'Notes and Links' }).getByText('Page 1 ·').waitFor()
await shot('notes')
await page.setViewportSize({ width: 390, height: 844 })
await shot('notes-phone')
assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'the page is wider than a phone')
await page.setViewportSize({ width: 1200, height: 860 })

await page.getByRole('radio', { name: 'Sage' }).click()
assert.deepEqual(await page.locator('blockquote').allInnerTexts(), ['Field Guide'])
assert.equal(await page.getByText('Look at the sky here').count(), 0)
await page.getByRole('radio', { name: 'All colours' }).click()
await page.getByRole('searchbox', { name: 'Search quotes and notes' }).fill('SKY')
assert.equal(await page.getByRole('region').count(), 1)
await page.getByRole('searchbox', { name: 'Search quotes and notes' }).fill('')
await page.getByRole('combobox', { name: 'Book' }).selectOption(books['Notes and Links'])
assert.equal(await page.getByRole('region').count(), 1)
await page.getByRole('combobox', { name: 'Book' }).selectOption('')

const download = page.waitForEvent('download')
await page.getByRole('button', { name: 'Export all' }).click()
const file = await download
assert.match(file.suggestedFilename(), /^Cafe notes \d{4}-\d\d-\d\d\.zip$/)
const zip = readFileSync(await file.path())
assert.equal(zip.subarray(0, 2).toString(), 'PK')
for (const part of ['> Field Guide', 'Look at the sky here', 'Sample Series']) assert.ok(zip.includes(part), part)

await page.getByRole('region', { name: 'Sample Series #2' }).getByRole('link', { name: /^Page 2/ }).click()
await page.waitForFunction(() => /Page 2\b|^2$/m.test(document.querySelector('footer')?.innerText ?? '') || document.querySelector('[aria-label="Go to page"]')?.value === '2')
await page.goBack()
await page.getByText('Field Guide', { exact: true }).click()
await page.locator('[data-pdf-highlight]').first().waitFor()
await shot('pdf')
await page.goBack()
await page.locator('blockquote').first().waitFor()
const quote = await page.getByRole('region', { name: 'Notes and Links' }).locator('blockquote').innerText()
await page.getByRole('region', { name: 'Notes and Links' }).locator('blockquote').click()
await page.locator('[data-reader-surface] iframe:visible').first().contentFrame().getByText(quote.slice(0, 12)).first().waitFor()
await page.waitForTimeout(700)
const drawn = await page.locator('[data-reader-surface] iframe:visible').first().contentFrame().locator('body').evaluate((body) =>
  [...body.ownerDocument.defaultView.CSS.highlights.values()].flatMap((ranges) => [...ranges].map((range) => range.toString())))
assert.ok(drawn.includes(quote), `the highlight is drawn on ${JSON.stringify(drawn)}`)
await shot('epub')
// Choosing the highlight opens its note.
await page.locator('[data-reader-surface] iframe:visible').first().contentFrame().locator('p').first().click({ position: { x: 20, y: 10 } })
const dialog = page.getByRole('dialog', { name: 'Edit highlight' })
await dialog.getByRole('textbox', { name: 'Note' }).fill('A **first** thought\n- with a list')
await dialog.getByRole('textbox', { name: 'Tags' }).fill('Nature, #to read, nature')
await dialog.getByRole('combobox', { name: 'Style' }).selectOption('underline')
await dialog.getByRole('combobox', { name: 'Color' }).selectOption('lavender')
await shot('highlight')
await dialog.getByRole('button', { name: /^Save/ }).click()
await dialog.waitFor({ state: 'detached' })
await shot('underline')
// A comic's notes, in its reader.
await page.goto(`${base}/read/${books['Sample Series #2']}?restart=1`)
await page.getByRole('button', { name: 'Notes', exact: true }).click()
const panel = page.getByRole('dialog').filter({ hasText: 'Look at the sky here' })
await shot('comic-notes')
const saving = page.waitForEvent('download')
await panel.getByRole('button', { name: 'Export Markdown' }).click()
const markdown = readFileSync(await (await saving).path(), 'utf8')
assert.match(markdown, /## Page notes\n\nLook at the sky here\n\n<sub>Page 2 .*#nature<\/sub>/)
await panel.getByRole('button', { name: 'Go to page' }).click()
await panel.waitFor({ state: 'detached' })
await page.goto(`${base}/notes`)
await page.getByText('with a list').waitFor()
assert.equal(await page.locator('strong', { hasText: 'first' }).count(), 1)
// Tags, in whichever case, and names for the colours (B7.3).
await page.getByRole('combobox', { name: 'Tag' }).selectOption({ label: 'Nature' })
assert.equal(await page.getByRole('region').count(), 2)
await page.getByRole('combobox', { name: 'Tag' }).selectOption('')
await page.getByRole('button', { name: 'Name colours' }).click()
const naming = page.getByRole('form', { name: 'Name colours' })
await naming.getByRole('textbox', { name: 'Lavender' }).fill('Disagree')
await shot('naming')
await naming.getByRole('button', { name: 'Save names' }).click()
await page.getByRole('radio', { name: 'Disagree' }).click()
assert.deepEqual(await page.locator('blockquote').allInnerTexts(), [quote])
await page.reload()
await page.getByRole('radio', { name: 'Disagree' }).waitFor()
await shot('named')
// A quote as text or as a picture, and past highlights in the library once asked for (B7.7).
await page.getByRole('region', { name: 'A Small Field Guide' }).getByRole('button', { name: 'Share' }).click()
const share = page.getByRole('dialog', { name: 'Share quote' })
await share.getByText('— ').waitFor()
await share.getByRole('button', { name: 'Dark' }).click()
const picture = page.waitForEvent('download')
await share.getByRole('button', { name: 'Save picture' }).click()
const png = await picture
assert.match(png.suggestedFilename(), /Field Guide.*\.png$/)
assert.equal(readFileSync(await png.path()).subarray(1, 4).toString(), 'PNG')
await shot('share')
await page.keyboard.press('Escape')
await put('Notes and Links', 'highlights', `e2e-past-${Date.now()}`, { color: 'rose', note: '', updatedAt: Date.now() - 3 * 86_400_000,
  locator: { href: 'chapter.xhtml', type: 'application/xhtml+xml', locations: { position: 1, progression: 0 }, text: { highlight: 'Something from days ago' } } })
await page.goto(base)
await page.getByRole('link', { name: 'Notes', exact: true }).waitFor()
assert.equal(await page.getByRole('region', { name: 'From your highlights' }).count(), 0)
await page.goto(`${base}/notes`)
await page.getByRole('checkbox', { name: /past highlights/ }).check()
await page.goto(base)
const past = page.getByRole('region', { name: 'From your highlights' })
await past.waitFor()
assert.equal(await past.getByRole('link').count(), 1)
await shot('look-back')
await past.getByRole('link', { name: /Something from days ago/ }).click()
await page.waitForURL(/\/read\//)
assert.deepEqual(errors, [])
await browser.close()
console.log('ok   notes from every book')
