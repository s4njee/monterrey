// The app's script for tapped drawings (app/assets/reader/drawings.js, B3.3), in a page of its own:
// what it draws, what Readium still hears, and what the app is told. Needs no server.
//   node e2e/app-drawings.mjs [folder for the pictures]
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const out = process.argv[2]
const script = (name) => readFileSync(new URL(`../../app/assets/reader/${name}`, import.meta.url), 'utf8')
const dot = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64')
const book = `<body style="background:#123456;color:#fff;margin:0"><style>.k{fill:gold;stroke:currentColor}</style>
  <img id="file" src="a.svg" style="width:300px;height:150px;display:block">
  <figure><svg id="s" viewBox="0 0 100 50" width="400" height="200"><rect class="k" x="10" y="10" width="30" height="30"/>
    <svg x="50" y="0" width="40" height="40"><circle id="inside" cx="20" cy="20" r="15" class="k"/></svg>
    <image href="i.png" x="80" y="40" width="9" height="9"/></svg><figcaption>Fig. <b>one</b></figcaption></figure>
  <p id="text">text</p><a href="#x"><svg id="link" width="100" height="100"><rect width="100" height="100"/></svg></a>`

const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
try {
  for (const ios of [false, true]) {
    const page = await browser.newPage({ viewport: { width: 800, height: 900 } })
    await page.route('http://book/**', (route) => {
      const url = route.request().url()
      return route.fulfill(url.endsWith('.png') ? { contentType: 'image/png', body: dot }
        : url.endsWith('.svg') ? { contentType: 'image/svg+xml', body: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 5"><path d="M0 0L10 5" stroke="red"/></svg>' }
          : { contentType: 'text/html', body: book })
    })
    await page.goto('http://book/x.html')
    await page.evaluate((ios) => { if (ios) window.webkit = { messageHandlers: {} } }, ios)
    for (const name of ['drawings.js', 'tap-zones.js']) await page.evaluate(script(name))
    // Where Readium listens: after the app's scripts, to pointers on iOS and clicks on Android.
    await page.evaluate((kind) => {
      window.heard = []
      document.addEventListener(kind, (event) => window.heard.push(event.clientX), true)
    }, ios ? 'pointerup' : 'click')

    async function tap(id) {
      await page.evaluate(() => { window.heard.length = 0 })
      await page.locator(`#${id}`).click()
      const answer = await page.waitForFunction(() => {
        const said = window.__cafeDrawing()
        return said && said !== 'wait' ? said : null
      }).then((handle) => handle.jsonValue())
      assert.equal(await page.evaluate(() => window.__cafeDrawing()), '', 'told once')
      const heard = await page.evaluate(() => window.heard)
      return { answer: answer.startsWith('{') ? JSON.parse(answer) : answer, heard }
    }
    /** The picture's size and two of its pixels: a corner, and one at a place given in shares. */
    const pixels = (png, x, y) => page.evaluate(async ([png, x, y]) => {
      const image = new Image()
      image.src = `data:image/png;base64,${png}`
      await image.decode()
      const canvas = new OffscreenCanvas(image.width, image.height), context = canvas.getContext('2d')
      context.drawImage(image, 0, 0)
      const at = (x, y) => [...context.getImageData(Math.round(x), Math.round(y), 1, 1).data].join()
      return [image.width, image.height, at(2, image.height - 3), at(image.width * x, image.height * y)]
    }, [png, x, y])

    const file = await tap('file')
    assert.deepEqual(await pixels(file.answer.png, 0.75, 0.25), [2400, 1200, '255,255,255,255', '255,255,255,255'])
    // On iOS Readium hears the finger lift, but in the middle, where nothing turns.
    assert.deepEqual(file.heard, ios ? [400] : [])

    const inside = await tap('inside')
    assert.equal(inside.answer.caption, 'Fig. one')
    // The page's colour behind it, and the page's styles on it.
    assert.deepEqual(await pixels(inside.answer.png, 0.7, 0.4), [2400, 1200, '18,52,86,255', '255,215,0,255'])
    if (out) for (const [name, { answer }] of Object.entries({ file, inside })) {
      writeFileSync(join(out, `${name}.png`), Buffer.from(answer.png, 'base64'))
    }

    assert.deepEqual(await tap('text'), { answer: 'none', heard: [400] })
    assert.deepEqual(await tap('link'), { answer: 'none', heard: [50] })
    await page.close()
    console.log(`ok   ${ios ? 'iOS' : 'Android'}`)
  }
} finally {
  await browser.close()
}
