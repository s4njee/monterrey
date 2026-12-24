// The app's script for the reading aids (app/assets/reader/aids.js, B3.11, B3.12), in a page of its own:
// the ruler, scrolling by itself, and the taps held for a slide or a fade. Needs no server.
//   node e2e/app-aids.mjs [folder for the pictures]
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const out = process.argv[2]
const script = (name) => readFileSync(new URL(`../../app/assets/reader/${name}`, import.meta.url), 'utf8')
const lines = (count, from = 1) => Array.from({ length: count }, (_, i) => `<p>Line ${from + i} of the text</p>`).join('')
const usual = { ruler: 0, paper: '#fafafa', scrolled: false, rtl: false, zones: 'sides', held: false }

const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
try {
  for (const ios of [false, true]) {
    const open = async (body) => {
      const page = await browser.newPage({ viewport: { width: 600, height: 400 } })
      await page.setContent(`<style>body{margin:0;font:20px/40px serif}p{margin:0;height:40px;padding:0 20px}</style>${body}`)
      await page.evaluate((ios) => { if (ios) window.webkit = { messageHandlers: {} } }, ios)
      for (const name of ['aids.js', 'tap-zones.js']) await page.evaluate(script(name))
      await page.evaluate((kind) => {
        window.heard = []
        document.addEventListener(kind, (event) => window.heard.push(event.clientX), true)
      }, ios ? 'pointerup' : 'click')
      return {
        page,
        ask: (ask) => page.evaluate((ask) => window.__cafeAid(ask), ask),
        look: (change) => page.evaluate((look) => window.__cafeAid({ look }), { ...usual, ...change }),
        band: () => page.evaluate(() => {
          const box = document.querySelector('[data-reading-ruler]')?.getBoundingClientRect()
          return box && [Math.floor(box.top / 40), Math.round(box.height / 40)]
        }),
        heard: () => page.evaluate(() => window.heard.splice(0)),
      }
    }

    // The ruler, two lines at a time over ten.
    let { page, ask, look, band, heard } = await open(lines(10))
    await look({ ruler: 2 })
    assert.deepEqual(await band(), [0, 2])
    assert.equal(await ask({ step: false }), 'edge')
    for (let i = 1; i < 5; i++) {
      assert.equal(await ask({ step: true }), 'moved')
      assert.deepEqual(await band(), [i * 2, 2])
    }
    assert.equal(await ask({ step: true }), 'edge')
    if (out) await page.screenshot({ path: join(out, 'app-ruler.png') })
    // A tap on a line takes it there; one on the band is Readium's.
    await page.mouse.click(300, 140)
    assert.deepEqual(await band(), [3, 2])
    assert.equal(await ask({ tap: true }), 'ruler')
    assert.equal(await ask({ tap: true }), '', 'told once')
    assert.deepEqual(await heard(), ios ? [300] : [])
    await page.mouse.click(300, 140)
    assert.equal(await ask({ tap: true }), 'none')
    assert.deepEqual(await heard(), [300])
    await look({})
    assert.equal(await band(), undefined)
    await page.close()

    // Held taps: the app's when it asks in time, Readium's otherwise.
    ;({ page, ask, look, heard } = await open(lines(10)))
    for (const [rtl, zones, x, answer] of [
      [false, 'sides', 590, 'forward'], [false, 'sides', 10, 'back'], [true, 'sides', 10, 'forward'], [false, 'forward', 10, 'forward'],
    ]) {
      await look({ held: true, rtl, zones })
      await page.mouse.click(x, 200)
      assert.equal(await ask({ tap: true }), answer)
      await page.waitForTimeout(400)
      assert.deepEqual(await heard(), ios ? [300] : [], 'Readium turns nothing')
    }
    await look({ held: true })
    await page.mouse.click(590, 200)
    await page.waitForTimeout(400)
    assert.deepEqual(await heard(), [599], 'not asked: Readium turns the page')
    assert.equal(await ask({ tap: true }), '')
    await look({ held: true, zones: 'off' })
    await page.mouse.click(590, 200)
    assert.equal(await ask({ tap: true }), 'none')
    await page.close()

    // A field in the book's page has the keyboard, so the app's keys are letters (B5.1).
    ;({ page, ask } = await open(`<input id="answer"><p contenteditable>Write here</p>${lines(3)}`))
    for (const [place, typing] of [['p:last-child', 'no'], ['#answer', 'yes'], ['p:last-child', 'no'], ['[contenteditable]', 'yes']]) {
      await page.click(place)
      assert.equal(await ask({ typing: true }), typing, place)
    }
    await page.close()

    // Scrolling by itself, to the end, and no longer once nobody asks.
    ;({ page, ask, look } = await open(lines(14)))
    const top = () => page.evaluate(() => document.scrollingElement.scrollTop)
    await look({ scrolled: true })
    assert.equal(await ask({ scroll: 100 }), 'on')
    await page.waitForTimeout(500)
    const moved = await top()
    assert.ok(moved > 20 && moved < 80, `${moved} px in half a second`)
    await ask({ scroll: 0 })
    const stopped = await top()
    await page.waitForTimeout(200)
    assert.ok(Math.abs(await top() - stopped) < 3)
    await ask({ scroll: 20 })
    await page.waitForTimeout(1800)
    const left = await top()
    await page.waitForTimeout(300)
    assert.equal(await top(), left, 'stops when no longer asked')
    let answer
    for (let i = 0; i < 12 && answer !== 'end'; i++) {
      answer = await ask({ scroll: 400 })
      await page.waitForTimeout(400)
    }
    assert.equal(answer, 'end')
    assert.ok(await top() >= 158) // of 160
    await page.close()
    console.log(`ok   ${ios ? 'iOS' : 'Android'} events`)
  }
} finally {
  await browser.close()
}
