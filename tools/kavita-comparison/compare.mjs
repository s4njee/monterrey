// Measures Cafe and Kavita on the same books, one at a time, in containers held to the same memory
// and processor time, and prints the tables of docs/kavita-comparison.md (backlog B14.8).
//
//   python3 -I tools/kavita-comparison/make_library.py /somewhere/library
//   docker build -f docker/Dockerfile -t cafe-compare .
//   (cd web && npm ci)
//   node tools/kavita-comparison/compare.mjs /somewhere/library [cafe image] [Kavita image]
//
// Needs Linux, Docker, and Chrome or Chromium: CHROME is its path. As root it also empties the
// system's file cache before each scan. RUNS (3) is how many times each server starts afresh,
// BOOKS (10) how many comics and EPUBs are opened each time, OUT a file for every number it took.
import { execFileSync } from 'node:child_process'
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import os from 'node:os'
import path from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

const { chromium } = createRequire(new URL('../../web/package.json', import.meta.url))('playwright-core')

const library = path.resolve(process.argv[2] ?? '')
const pinned = readFileSync(new URL('../../compose.yaml', import.meta.url), 'utf8').match(/image: (jvmilazz0\/kavita:\S+)/)[1]
const images = { cafe: process.argv[3] ?? 'cafe-compare', kavita: process.argv[4] ?? pinned }
const runs = Number(process.env.RUNS ?? 3)
const books = Number(process.env.BOOKS ?? 10)
/** For each connection: one that isn't counted, those that are, and those whose pages are turned. */
const turned = 5, needed = 1 + books + turned
const memory = process.env.MEMORY ?? '2g'
const cpus = process.env.CPUS ?? '2'
const user = 'ada', password = 'Paper and ink 1871'
const base = 'http://127.0.0.1:18099'
/** A home connection from outside: 25 Mbit/s, and 30 ms there and back. */
const away = { offline: false, latency: 30, downloadThroughput: 25e6 / 8, uploadThroughput: 10e6 / 8 }

if (!process.argv[2] || !existsSync(path.join(library, 'Comics')) || !existsSync(path.join(library, 'Books'))) {
  console.error('usage: compare.mjs LIBRARY [cafe image] [Kavita image], with a LIBRARY from make_library.py')
  process.exit(2)
}
const inFolder = (name) => readdirSync(path.join(library, name), { recursive: true, withFileTypes: true }).filter((e) => e.isFile()).length
const counts = { Comics: inFolder('Comics'), Books: inFolder('Books') }

const docker = (...args) => execFileSync('docker', args, { encoding: 'utf8' }).trim()
const median = (list) => { const s = [...list].sort((a, b) => a - b); return s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2 }
const log = (...args) => console.error(new Date().toISOString().slice(11, 19), ...args)

async function call(method, url, { body, headers, ok = true } = {}) {
  const res = await fetch(base + url, { method, headers: { ...(body && { 'Content-Type': 'application/json' }), ...headers }, body: body && JSON.stringify(body) })
  const text = await res.text()
  if (ok && !res.ok) throw new Error(`${method} ${url}: ${res.status} ${text.slice(0, 300)}`)
  return { status: res.status, headers: res.headers, data: text && /json/.test(res.headers.get('content-type') ?? '') ? JSON.parse(text) : text }
}

const cafe = {
  name: 'Cafe',
  container: (data) => ['-v', `${data}:/data`, '-p', '127.0.0.1:18099:8080', '-e', 'MONTERREY_LIBRARY_ROOT=/books'],
  up: '/healthz',
  async signUp() {
    const res = await call('POST', '/api/setup', { body: { username: user, password, client: 'web' } })
    this.headers = { Cookie: res.headers.getSetCookie().map((c) => c.split(';')[0]).join('; '), 'X-Monterrey-CSRF': '1' }
    this.ids = {}
  },
  async addLibrary(name) {
    this.ids[name] = (await call('POST', '/api/admin/libraries', { headers: this.headers, body: { name, kind: name.toLowerCase(), folders: [`/books/${name}`] } })).data.id
  },
  rescan(name) { return call('POST', '/api/admin/scan', { headers: this.headers, body: { libraryId: this.ids[name] } }) },
  async listed() { return (await call('GET', '/api/books?limit=1', { headers: this.headers })).data.total },
  async signIn(page) {
    await page.goto(base)
    await page.getByLabel('Username').fill(user)
    await page.getByLabel('Password').fill(password)
    await page.keyboard.press('Enter')
    await page.getByRole('link', { name: 'Admin' }).first().waitFor()
  },
  home: () => '/',
  shelf() { return `/?library=${this.ids.Comics}&shelf=all&view=series` },
  async readers(name) {
    const list = (await call('GET', `/api/books?library=${this.ids[name]}&sort=title&limit=200`, { headers: this.headers })).data.items
    return list.map((b) => `/read/${b.id}`)
  },
}

const kavita = {
  name: 'Kavita',
  container: (data) => ['-v', `${data}:/kavita/config`, '-p', '127.0.0.1:18099:5000'],
  up: '/api/health',
  async signUp() {
    const { data } = await call('POST', '/api/Account/register', { body: { username: user, password, email: '' } })
    this.headers = { Authorization: `Bearer ${data.token}` }
    this.ids = {}
  },
  async addLibrary(name) {
    const [type, metadataProvider] = name === 'Comics' ? [1, 2] : [2, 2]
    const { data } = await call('POST', '/api/Library/create', {
      headers: this.headers,
      body: {
        id: 0, name, type, metadataProvider, folders: [`/books/${name}`], fileGroupTypes: [1, 2, 3, 4], excludePatterns: [], defaultLanguage: '',
        folderWatching: true, includeInDashboard: true, includeInSearch: true, manageCollections: true, manageReadingLists: true, enableMetadata: true,
        allowScrobbling: false, allowMetadataMatching: false, removePrefixForSortName: false, inheritWebLinksFromFirstChapter: false,
      },
    })
    this.ids[name] = data.id
  },
  rescan(name) { return call('POST', `/api/Library/scan?libraryId=${this.ids[name]}&force=false`, { headers: this.headers }) },
  async listed() { return (await call('GET', '/api/Stats/server/stats', { headers: this.headers })).data.totalFiles },
  async signIn(page) {
    await page.goto(`${base}/login`)
    await page.locator('input[type=password]').waitFor()
    await page.locator('input').first().fill(user)
    await page.locator('input[type=password]').fill(password)
    await page.keyboard.press('Enter')
    await page.waitForURL(/\/home/)
  },
  home: () => '/home',
  shelf() { return `/library/${this.ids.Comics}` },
  async readers(name) {
    const { data: series } = await call('POST', '/api/Series/all-v2?pageNumber=1&pageSize=1000', { headers: this.headers, body: { statements: [], combination: 1, limitTo: 0, sortOptions: { sortField: 1, isAscending: true } } })
    const out = []
    for (const s of series.filter((s) => s.libraryId === this.ids[name])) {
      if (out.length >= 2 * needed) break
      for (const v of (await call('GET', `/api/Series/volumes?seriesId=${s.id}`, { headers: this.headers })).data) {
        for (const c of v.chapters) out.push(`/library/${s.libraryId}/series/${s.id}/${name === 'Comics' ? 'manga' : 'book'}/${c.id}`)
      }
    }
    return out
  },
}

// ---- what a container uses, from its cgroup (version 1 or 2) ----

function meters(id) {
  const one = `/sys/fs/cgroup/memory/docker/${id}`
  const two = [`/sys/fs/cgroup/system.slice/docker-${id}.scope`, `/sys/fs/cgroup/docker/${id}`].find((p) => existsSync(p))
  const v1 = existsSync(one)
  if (!v1 && !two) throw new Error('no cgroup for the container: this needs Docker on Linux, with its usual cgroup folders')
  const field = (text, name) => Number(text.match(new RegExp(`^${name} (\\d+)$`, 'm'))?.[1] ?? 0)
  return {
    /** Processor time so far, in seconds. */
    cpu: () => v1 ? Number(readFileSync(`/sys/fs/cgroup/cpuacct/docker/${id}/cpuacct.usage`, 'utf8')) / 1e9
      : field(readFileSync(`${two}/cpu.stat`, 'utf8'), 'usage_usec') / 1e6,
    /** Memory the server holds, in MB, without the files the system keeps cached for it. */
    held() {
      const text = readFileSync(`${v1 ? one : two}/memory.stat`, 'utf8')
      return (v1 ? field(text, 'total_rss') + field(text, 'total_shmem') : field(text, 'anon') + field(text, 'shmem')) / 1e6
    },
  }
}

/** Runs start, then waits until the server has been quiet for 20 seconds. The work ended with the
 *  last half second that took over a tenth of a core. The same rule for both servers, since each
 *  one says something else when it's "done". */
async function untilQuiet(meter, start, listed) {
  const cpu0 = meter.cpu(), t0 = performance.now()
  await start()
  let peak = 0, last = 0, seen, before = { t: performance.now(), cpu: meter.cpu() }, asked = 0
  for (;;) {
    await sleep(100)
    const now = { t: performance.now(), cpu: meter.cpu() }
    peak = Math.max(peak, meter.held())
    if (now.t - before.t >= 500) {
      if ((now.cpu - before.cpu) / ((now.t - before.t) / 1000) > 0.1) last = now.t
      before = now
    }
    if (listed && !seen && now.t - asked > 1000) {
      asked = now.t
      if (await listed()) seen = performance.now()
      continue
    }
    if (now.t - Math.max(last, t0) > 20_000 && (!listed || seen)) {
      return { seconds: (Math.max(last, t0) - t0) / 1000, cpu: meter.cpu() - cpu0, peak, listed: seen && (seen - t0) / 1000 }
    }
    if (now.t - t0 > 3 * 3600_000) throw new Error('still busy after three hours')
  }
}

function emptyFileCache() {
  try { execFileSync('sync'); writeFileSync('/proc/sys/vm/drop_caches', '3'); return true } catch { return false }
}

// ---- in the browser ----

/** Runs in the page: notes when something is first on the screen, checked before each frame is drawn. */
function watch() {
  const inView = (e) => { const r = e.getBoundingClientRect(); return r.width > 60 && r.height > 80 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth }
  const loaded = (i) => i.complete && i.naturalWidth > 0
  const visible = (e) => e.checkVisibility({ opacityProperty: true, visibilityProperty: true })
  const tests = {
    // Every cover on the screen, once there are some.
    covers() { const all = [...document.images].filter(inView); return all.length >= 6 && all.every(loaded) },
    // The comic page in the middle of the window.
    page() {
      const r = (e) => e.getBoundingClientRect(), x = innerWidth / 2, y = innerHeight / 2
      return [...document.images].find((i) => { const b = r(i); return b.width > 300 && b.left <= x && b.right >= x && b.top <= y && b.bottom >= y && loaded(i) && visible(i) })?.currentSrc
    },
    // The first chapter's heading, in the page or in a frame that shows.
    text() {
      const heading = (doc) => [...doc.querySelectorAll('h1')].some((h) => h.textContent.trim() === 'Chapter 1' && visible(h))
      return heading(document) || [...document.querySelectorAll('iframe')].some((f) => { try { return visible(f) && heading(f.contentDocument) } catch { return false } })
    },
  }
  globalThis.__now = (what) => tests[what]()
  globalThis.__until = (what, not) => new Promise((resolve) => {
    let at
    const look = () => {
      const now = performance.now(), found = tests[what]()
      if (!found || found === not) at = undefined
      else at ??= { ms: now, found }
      // Covers may still come after the first six: they have to stay complete.
      if (at && now - at.ms >= (what === 'covers' ? 500 : 0)) resolve(at)
      else requestAnimationFrame(look)
    }
    look()
  })
  // From before the page's own scripts run, so that nothing is seen late.
  const wanted = /[?&#]__watch=(\w+)/.exec(globalThis.name)?.[1]
  if (wanted && globalThis === top) globalThis.__first = globalThis.__until(wanted)
}

async function opened(page, what, url) {
  await page.evaluate((w) => { globalThis.name = `?__watch=${w}` }, what)
  let bytes = 0
  const count = ({ encodedDataLength }) => { bytes += encodedDataLength }
  page.cdp.on('Network.loadingFinished', count)
  await page.goto(base + url, { waitUntil: 'commit' })
  const { ms } = await page.evaluate(() => Promise.race([globalThis.__first, new Promise((_, no) => { setTimeout(() => no(new Error('nothing showed in 60 s')), 60_000) })]))
  await sleep(500)
  page.cdp.off('Network.loadingFinished', count)
  return { ms, kb: bytes / 1000 }
}

async function browse(server, browser, network, comics, epubs) {
  const out = { homeFirst: [], home: [], shelf: [], comic: [], comicAgain: [], epub: [], turn: [], fastTurn: [], kb: {} }
  const open = async (options) => {
    const context = await browser.newContext(options)
    await context.addInitScript(watch)
    const page = await context.newPage()
    page.cdp = await context.newCDPSession(page)
    await page.cdp.send('Network.enable')
    if (network) await page.cdp.send('Network.emulateNetworkConditions', network)
    return page
  }
  const upright = { viewport: { width: 900, height: 1200 } }, wide = { viewport: { width: 1440, height: 900 } }
  let page = await open(wide)
  await server.signIn(page)
  const storageState = await page.context().storageState()
  await page.context().close()
  // The first visit has nothing kept in the browser; later ones do.
  for (let i = 0; i < 3; i++) {
    page = await open({ ...wide, storageState })
    const first = await opened(page, 'covers', server.home())
    out.homeFirst.push(first.ms)
    out.kb.home = first.kb
    await page.goto('about:blank')
    out.home.push((await opened(page, 'covers', server.home())).ms)
    await opened(page, 'covers', server.shelf())
    out.shelf.push((await opened(page, 'covers', server.shelf())).ms)
    if (i < 2) await page.context().close()
  }
  await page.setViewportSize(upright.viewport)
  // One of each that isn't counted loads the readers' own scripts.
  await opened(page, 'page', comics.pop())
  await opened(page, 'text', epubs.pop())
  const toTurn = comics.splice(books)
  for (const url of comics) out.comic.push((await opened(page, 'page', url)).ms)
  for (const url of comics) out.comicAgain.push((await opened(page, 'page', url)).ms)
  for (const url of epubs) out.epub.push((await opened(page, 'text', url)).ms)
  // Each comic's first turns at a reader's pace, and the rest as fast as they come.
  const kb = []
  for (const url of toTurn) {
    let bytes = 0, pages = 1
    const count = ({ encodedDataLength }) => { bytes += encodedDataLength }
    page.cdp.on('Network.loadingFinished', count)
    await opened(page, 'page', url)
    for (let n = 1; n < 19; n++) {
      if (n <= 9) await sleep(1000)
      await page.evaluate(() => {
        const had = globalThis.__now('page')
        globalThis.__turned = new Promise((resolve, reject) => {
          addEventListener('keydown', (e) => { globalThis.__until('page', had).then((at) => resolve(at.ms - e.timeStamp)) }, { once: true, capture: true })
          setTimeout(() => reject(new Error('the page did not turn in 30 s')), 30_000)
        })
      })
      await page.keyboard.press('ArrowRight')
      const ms = await page.evaluate(() => globalThis.__turned)
      ;(n <= 9 ? out.turn : out.fastTurn).push(ms)
      pages++
    }
    page.cdp.off('Network.loadingFinished', count)
    kb.push(bytes / 1000 / pages)
  }
  out.kb.page = median(kb)
  await page.context().close()
  return out
}

// ---- one after the other ----

async function measure(server, run) {
  const data = mkdtempSync(path.join(process.env.WORK ?? os.tmpdir(), `compare-${server.name.toLowerCase()}-`))
  const container = `compare-${server.name.toLowerCase()}-${process.pid}`
  const out = {}
  try {
    const cached = !emptyFileCache()
    if (cached && run === 0) log('not root: the books may already be in the file cache')
    docker('run', '-d', '--name', container, '--restart', 'unless-stopped', '--memory', memory, '--memory-swap', memory, '--cpus', cpus,
      '--user', `${process.getuid()}:${process.getgid()}`, '-v', `${library}:/books:ro`, ...server.container(data), images[server.name.toLowerCase()])
    const meter = meters(docker('inspect', '-f', '{{.Id}}', container))
    const up = async () => {
      for (let i = 0; ; i++) {
        if (await fetch(base + server.up).then((r) => r.ok, () => false)) return
        if (i > 600) throw new Error(`${server.name} doesn't answer: ${docker('logs', '--tail', '20', container)}`)
        await sleep(200)
      }
    }
    await up()
    await untilQuiet(meter, () => server.signUp())
    let had = 0
    for (const name of ['Comics', 'Books']) {
      emptyFileCache()
      had += counts[name]
      const total = had
      out[`first${name}`] = await untilQuiet(meter, () => server.addLibrary(name), async () => await server.listed() >= total)
      log(server.name, name, JSON.stringify(out[`first${name}`]))
    }
    await sleep(60_000)
    out.idleAfterScan = meter.held()
    for (const name of ['Comics', 'Books']) {
      emptyFileCache()
      out[`again${name}`] = await untilQuiet(meter, () => server.rescan(name))
      log(server.name, name, 'again', JSON.stringify(out[`again${name}`]))
    }
    out.disk = Number(execFileSync('du', ['-sb', data], { encoding: 'utf8' }).split('\t')[0]) / 1e6
    if (run === 0) {
      const comics = await server.readers('Comics'), epubs = await server.readers('Books')
      if (comics.length < 2 * needed || epubs.length < 2 * needed) throw new Error(`needs ${2 * needed} comics and EPUBs`)
      const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable', args: ['--no-sandbox'] })
      // Different books for each connection, so that every one is opened for the first time.
      out.near = await browse(server, browser, undefined, comics.slice(0, needed), epubs.slice(0, books + 1))
      out.away = await browse(server, browser, away, comics.slice(needed, 2 * needed), epubs.slice(needed, needed + books + 1))
      await browser.close()
      log(server.name, 'browser', JSON.stringify(out.near), JSON.stringify(out.away))
    }
    docker('restart', container)
    await up()
    await server.listed()
    await sleep(60_000)
    out.idle = meters(docker('inspect', '-f', '{{.Id}}', container)).held()
    log(server.name, 'idle', out.idleAfterScan, out.idle, 'disk', out.disk)
    return out
  } finally {
    docker('rm', '-f', container)
    rmSync(data, { recursive: true, force: true })
  }
}

const results = { Cafe: [], Kavita: [] }
for (let run = 0; run < runs; run++) {
  for (const server of [cafe, kavita]) {
    log(server.name, `run ${run + 1} of ${runs}`)
    results[server.name].push(await measure(server, run))
    if (process.env.OUT) writeFileSync(process.env.OUT, JSON.stringify({ images, memory, cpus, counts, results }, null, 1))
  }
}

const seconds = (n) => n < 0.5 ? 'under 0.5 s' : n < 10 ? `${n.toFixed(1)} s` : n < 120 ? `${Math.round(n)} s` : `${(n / 60).toFixed(1)} min`
const ms = (n) => n < 17 ? 'the next frame' : n < 1000 ? `${Math.round(n)} ms` : `${(n / 1000).toFixed(1)} s`
const mb = (n) => `${Math.round(n)} MB`
const slow = (list) => [...list].sort((a, b) => a - b)[Math.floor(list.length * 0.9)]
const row = (what, how, get, pick = median) => console.log(`| ${what} | ${['Cafe', 'Kavita'].map((s) => how(pick(results[s].map(get).filter((v) => v !== undefined).flat()))).join(' | ')} |`)

console.log(`${counts.Comics} comics and ${counts.Books} EPUBs, ${memory} of memory and ${cpus} cores of a ${os.cpus()[0].model}. The middle of ${runs} runs.\n`)
console.log('| | Cafe | Kavita |\n|---|---|---|')
for (const [name, what] of [['Comics', 'comics'], ['Books', 'EPUBs']]) {
  row(`First scan, ${what}: all listed`, seconds, (r) => r[`first${name}`].listed)
  row(`First scan, ${what}: finished`, seconds, (r) => r[`first${name}`].seconds)
  row(`First scan, ${what}: processor time`, seconds, (r) => r[`first${name}`].cpu)
  row(`First scan, ${what}: most memory held`, mb, (r) => r[`first${name}`].peak)
  row(`Scan again, ${what}, nothing changed: processor time`, (n) => `${n.toFixed(2)} s`, (r) => r[`again${name}`].cpu)
}
row('Memory held, a minute after the scans', mb, (r) => r.idleAfterScan)
row('Memory held, a minute after a restart', mb, (r) => r.idle)
row('Its own data on disk', mb, (r) => r.disk)
for (const [net, where] of [['near', 'on the same machine'], ['away', 'over 25 Mbit/s, 30 ms away']]) {
  console.log(`\nIn a browser ${where}:\n\n| | Cafe | Kavita |\n|---|---|---|`)
  for (const [key, what] of [['homeFirst', 'Home, on a first visit'], ['home', 'Home, visited before'], ['shelf', 'The comics library, by series'],
    ['comic', 'A comic, opened for the first time'], ['comicAgain', 'The same comic again'], ['epub', 'An EPUB, opened for the first time'],
    ['turn', 'A comic page turned, one a second'], ['fastTurn', 'A comic page turned, as fast as it goes']]) {
    row(what, ms, (r) => r[net]?.[key])
  }
  row('The slowest tenth of those took at least', ms, (r) => r[net]?.fastTurn, slow)
  row('Downloaded for Home, on a first visit', (n) => `${Math.round(n)} KB`, (r) => r[net]?.kb.home)
  row('Downloaded for each comic page', (n) => `${Math.round(n)} KB`, (r) => r[net]?.kb.page)
}
