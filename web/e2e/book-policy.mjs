// A book's scripts don't run, and its text, styles and pictures still show (B14.4).
//
//   node e2e/book-policy.mjs http://localhost:18090 USER PASSWORD
//
// Needs a temporary server whose library holds the book from
// tools/sample-library/make_fixtures.py --scripted.
import { chromium } from 'playwright-core'

const [base = 'http://localhost:18090', user, password] = process.argv.slice(2)
let failed = false
const check = (ok, what) => { console.log(ok ? 'ok  ' : 'FAIL', what); failed ||= !ok }

const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const context = await browser.newContext()
const page = await context.newPage()
await page.goto(base)
await page.getByLabel('Username').fill(user)
await page.getByLabel('Password', { exact: true }).fill(password)
await page.keyboard.press('Enter')
await page.getByRole('heading', { name: 'Library' }).waitFor()
const { items } = await page.evaluate(() => fetch('/api/books?limit=100').then((r) => r.json()))
const book = items.find((item) => item.title === 'Scripted Fixture')
check(book, 'the library has the scripted fixture')

await page.goto(`${base}/read/${book.id}`)
const frame = page.frameLocator('iframe').first()
await frame.getByText('Readable text stays.').waitFor()
await page.waitForTimeout(1000)
const chapter = page.frames().find((f) => f.url().startsWith('blob:'))
const shown = await chapter.evaluate(() => ({
  ran: document.documentElement.dataset.ran, image: document.images[0]?.naturalWidth,
  colour: getComputedStyle(document.querySelector('h1')).borderTopStyle,
}))
check(!shown.ran, 'no script ran in the reader')
check(shown.image > 0, 'its picture is drawn')
check(shown.colour === 'dashed', 'its styles apply')

const direct = await context.newPage()
await direct.goto(`${base}/api/books/${book.id}/pub/OEBPS/chapter.xhtml`)
check(!await direct.evaluate(() => document.documentElement.dataset.ran), 'no script runs in a chapter opened by itself')
await browser.close()
process.exit(failed ? 1 : 0)
