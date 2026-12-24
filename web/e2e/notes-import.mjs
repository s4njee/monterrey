// Bringing highlights in from a Kindle and from KOReader (B7.4): the preview, what's left out, and doing it twice.
// Requires a disposable Monterrey server whose library is make_fixtures.py's.
//   node e2e/notes-import.mjs http://127.0.0.1:18084 [screenshot folder]
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://127.0.0.1:18084'
const out = process.argv[3]
if (out) mkdirSync(out, { recursive: true })
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
const context = await browser.newContext({ viewport: { width: 1200, height: 1000 }, reducedMotion: 'reduce', deviceScaleFactor: out ? 2 : 1 })
const csrf = { 'X-Monterrey-CSRF': '1' }
const signedIn = await context.request.post(`${base}/api/auth/login`, { headers: csrf, data: {
  username: process.env.READING_TOOLS_USER ?? 'ada', password: process.env.READING_TOOLS_PASSWORD ?? 'a disposable password' } })
assert.equal(signedIn.status(), 200)
const { items } = await (await context.request.get(`${base}/api/books?limit=200`)).json()
const books = Object.fromEntries(items.map((book) => [book.title, book.id]))
const highlights = async (title) => (await (await context.request.get(`${base}/api/books/${books[title]}/highlights`)).json()).filter(({ value }) => !value.deleted)
const words = 'The tide table hung by the door, and nobody had corrected it since the harbour silted up.'.split(' ')
// Other words each run: what an earlier run imported and deleted isn't offered again. That's 20 runs on one server.
const imported = await (await context.request.get(`${base}/api/books/${books['Notes and Links']}/highlights`)).json()
const run = imported.filter(({ id }) => id.startsWith('import-')).length / 2
const quote = words.slice(5 + run % 5, words.length - Math.floor(run / 5) % 4).join(' ')
const noted = words.slice(run % 3, 6 + Math.floor(run / 3) % 7).join(' ')
for (const title of ['Notes and Links', 'A Small Field Guide']) for (const { id } of await highlights(title)) {
  await context.request.put(`${base}/api/books/${books[title]}/highlights/${id}`, { headers: csrf, data: { deleted: true, updatedAt: Date.now() } })
}
const clipping = (title, about, text) => `\uFEFF${title}\r\n- ${about} | Added on Monday, April 21, 2014 10:08:07 PM\r\n\r\n${text}\r\n==========\r\n`
const kindle = clipping('Notes and Links (Fixture, Ada)', 'Your Highlight on page 1 | Location 10-12', quote)
  + clipping('Notes and Links (Fixture, Ada)', 'Your Highlight on page 1 | Location 20-22', noted)
  + clipping('Notes and Links (Fixture, Ada)', 'Your Note on page 1 | Location 22', 'From a **Kindle**')
  + clipping('Notes and Links (Fixture, Ada)', 'Your Highlight on page 1 | Location 30-32', 'Words that are not in this edition')
  + clipping('A Book Elsewhere (Nobody)', 'Your Highlight on page 1 | Location 1-2', 'Anything')

const page = await context.newPage()
page.setDefaultTimeout(15_000)
const errors = []
page.on('pageerror', (error) => errors.push(error.message))
const shot = async (name) => { if (out) await page.screenshot({ path: join(out, `${name}.png`) }) }
await page.goto(`${base}/notes`)
const choose = (name, text) => page.getByLabel('Import…').setInputFiles({ name, mimeType: 'text/plain', buffer: Buffer.from(text) })
const preview = page.getByRole('region', { name: 'Import highlights' })

await choose('My Clippings.txt', kindle)
await preview.getByRole('button', { name: 'Add 2 highlights' }).waitFor()
await preview.getByText('Show them').click()
await preview.getByText('1 highlight isn’t in your copy').waitFor()
await preview.getByText('1 book isn’t an EPUB or PDF in your library').click()
await preview.getByText('A Book Elsewhere, Nobody').waitFor()
assert.equal((await highlights('Notes and Links')).length, 0, 'the preview saved something')
await shot('import')
await preview.getByRole('button', { name: 'Add 2 highlights' }).click()
await page.getByText('Added 2 highlights to 1 book.').waitFor()
const saved = await highlights('Notes and Links')
assert.deepEqual(saved.map(({ value }) => value.note).sort(), ['', 'From a **Kindle**'])
assert.equal(new Date(saved[0].updatedAt).getFullYear(), 2014)
await page.locator('blockquote', { hasText: noted }).click()
const drawn = () => page.locator('[data-reader-surface] iframe:visible').first().contentFrame().locator('body').evaluate((body) =>
  [...body.ownerDocument.defaultView.CSS.highlights.values()].flatMap((ranges) => [...ranges].map((range) => range.toString().replace(/\s+/g, ' '))))
await page.locator('[data-reader-surface] iframe:visible').first().contentFrame().locator('p').first().waitFor()
await page.waitForTimeout(1200)
assert.ok((await drawn()).includes(quote) && (await drawn()).includes(noted), `drawn: ${JSON.stringify(await drawn())}`)
await shot('imported')

// The same file again has nothing new.
await page.goto(`${base}/notes`)
await choose('My Clippings.txt', kindle)
await preview.getByText('There is nothing new to add from this file.').waitFor()
await preview.getByText('2 brought in before').waitFor()
await preview.getByRole('button', { name: 'Close' }).click()

// KOReader's file for a PDF, and one that isn't either.
await choose('metadata.pdf.lua', `return { ["annotations"] = { { ["color"] = "blue", ["datetime"] = "2024-05-06 07:08:09", ["drawer"] = "underscore",
  ["pageno"] = 2, ["text"] = "page two ${Date.now()}" } }, ["doc_pages"] = 12, ["doc_props"] = { ["title"] = "A Small Field Guide" } }`)
await preview.getByRole('button', { name: 'Add 1 highlight' }).click()
await page.getByText('Added 1 highlight to 1 book.').waitFor()
const [pdf] = await highlights('A Small Field Guide')
assert.deepEqual([pdf.value.locator.locations.position, pdf.value.style, pdf.value.color], [2, 'underline', 'lavender'])
await choose('notes.txt', 'hello')
await preview.getByRole('alert').getByText('No highlights were found').waitFor()
await preview.getByRole('button', { name: 'Close' }).click()

const download = page.waitForEvent('download')
await page.getByRole('button', { name: 'Export for Readwise' }).click()
const csv = readFileSync(await (await download).path(), 'utf8')
assert.match(csv, /^Highlight,Title,Author,URL,Note,Location,Date\n/)
assert.ok(csv.includes('From a **Kindle**,1,2014-04-2'), csv)
assert.deepEqual(errors, [])
await browser.close()
console.log('ok   highlights from a Kindle and KOReader')
