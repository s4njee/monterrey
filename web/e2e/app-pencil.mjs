// The app's pencil.js (B7.5) in a page of its own, laid out in columns as Readium does. Needs no server.
//   node e2e/app-pencil.mjs
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { chromium } from 'playwright-core'

const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
const page = await browser.newPage({ viewport: { width: 600, height: 400 } })
await page.setContent(`<html lang="en"><body style="margin:0;height:400px;columns:600px;column-gap:0;font:20px/30px serif">
  <p id="a" style="margin:20px">One fine morning, the <em>old</em> harbour woke early. Nobody had asked it to.</p>
  <p id="b" style="margin:20px">Second paragraph here.</p><p id="c" style="margin:20px" lang="ja">今日は東京に行きました。</p></body></html>`)
await page.addScriptTag({ content: readFileSync(new URL('../../app/assets/reader/pencil.js', import.meta.url), 'utf8') })
/** The middle of the nth place some words are. */
const at = (selector, words) => page.evaluate(([selector, words]) => {
  const walk = document.createTreeWalker(document.querySelector(selector), NodeFilter.SHOW_TEXT)
  for (let node = walk.nextNode(); node; node = walk.nextNode()) {
    const start = node.data.indexOf(words)
    if (start < 0) continue
    const range = document.createRange()
    range.setStart(node, start)
    range.setEnd(node, start + words.length)
    const box = range.getBoundingClientRect()
    return [box.x + box.width / 2, box.y + box.height / 2]
  }
}, [selector, words])
const tell = (step, [x, y]) => page.evaluate(([step, x, y]) => window.__cafePencil(step, x, y), [step, x, y])
const shown = () => page.evaluate(() => [...(CSS.highlights.get('cafe-pencil') ?? [])].map(String).join())
async function drag(from, ...to) {
  assert.equal(await tell('start', from), 'true')
  for (const place of to) assert.equal(await tell('move', place), '')
  return JSON.parse(await tell('end', to.at(-1)))
}

const fine = await at('#a', 'fine'), old = await at('#a', 'old')
const picked = await drag(fine, old)
assert.equal(picked.highlight, 'fine morning, the old')
assert.equal(picked.before.trim(), 'One')
assert.match(picked.after, /^ harbour woke early/)
assert.equal(await shown(), 'fine morning, the old', 'stays until the saved one is drawn')
await page.waitForTimeout(900)
assert.equal(await shown(), '')

// Backwards, over two paragraphs, one word, and Japanese, which has no spaces.
assert.equal((await drag(old, fine)).highlight, 'fine morning, the old')
assert.match((await drag(await at('#a', 'asked'), await at('#b', 'Second'))).highlight, /^asked it to\.\s+Second$/)
assert.equal((await drag(old, old)).highlight, 'old')
assert.equal((await drag(await at('#c', '東京'), await at('#c', '行'))).highlight.startsWith('東京に行'), true)
// It follows the pencil back.
assert.equal(await tell('start', fine), 'true')
await tell('move', old)
await tell('move', await at('#a', 'morning'))
assert.equal(await shown(), 'fine morning')
assert.equal(await tell('cancel', old), '')
await page.waitForTimeout(50)
assert.equal(await shown(), '')
// Beside the text, nothing starts.
assert.equal(await tell('start', [300, 380]), '')
assert.equal(await tell('end', old), '')
await browser.close()
console.log('ok   the app’s pencil')
