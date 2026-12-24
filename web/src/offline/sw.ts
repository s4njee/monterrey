// The service worker (B12.1): opens Cafe and the books kept for offline without the server.
// It's registered when the first book is kept and removed with the last (kept.ts), so a
// browser that keeps none never runs it. vite.config.ts builds it into /sw.js.
import { appCache, bookCache, byteRange, copyWillDo, fileKey, fontCache, keepHeader, serverAway } from './rules'

/** Every file of this build, and a name for the build. */
declare const appFiles: string[]
declare const appVersion: string

type Waiting = Event & { waitUntil(work: Promise<unknown>): void }
type Fetching = Waiting & { request: Request; respondWith(answer: Promise<Response>): void }
const worker = globalThis as unknown as {
  clients: { claim(): Promise<void> }
  addEventListener(type: 'install' | 'activate', act: (event: Waiting) => void): void
  addEventListener(type: 'fetch', act: (event: Fetching) => void): void
}
const app = appCache + appVersion

async function keepApp() {
  const cache = await caches.open(app)
  const files = [...appFiles]
  const next = async (): Promise<void> => {
    const file = files.pop()
    if (!file) return
    // Built files carry a hash of what's in them.
    const had = file.startsWith('/assets/') ? await caches.match(file) : undefined
    const response = had ?? await fetch(file, { cache: 'no-cache' })
    if (!response.ok) throw new Error(`${file}: ${response.status}`)
    await cache.put(file, response)
    return next()
  }
  await Promise.all(Array.from({ length: 6 }, next))
}

worker.addEventListener('install', (event) => event.waitUntil(keepApp()))

worker.addEventListener('activate', (event) => event.waitUntil((async () => {
  for (const name of await caches.keys()) {
    if (name.startsWith(appCache) && name !== app) await caches.delete(name)
  }
  await worker.clients.claim()
})()))

/** Doesn't open the cache, which would make it again after signing out has removed it: the page
 *  that's open can still ask for a script. */
const keptFile = (path: string) => caches.match(path, { cacheName: app })

/** The newest page from the server, or the kept one when it doesn't answer soon. */
async function page(request: Request) {
  const kept = () => keptFile('/')
  let slow: number | undefined
  const answer = fetch(request)
  answer.catch(() => {})
  try {
    const response = await Promise.race([answer, new Promise<undefined>((resolve) => { slow = Number(setTimeout(resolve, 4000)) })])
    if (response && !serverAway(response.status)) return response
    return await kept() ?? response ?? await answer
  } catch (error) {
    const copy = await kept()
    if (copy) return copy
    throw error
  } finally {
    clearTimeout(slow)
  }
}

async function appFile(request: Request, path: string) {
  return await keptFile(path) ?? fetch(request)
}

async function font(request: Request, path: string) {
  const had = await caches.match(path, { cacheName: fontCache })
  if (had) return had
  const response = await fetch(request)
  if (response.ok && response.status === 200) await (await caches.open(fontCache)).put(path, response.clone())
  return response
}

async function copyOf(key: string) {
  for (const name of (await caches.keys()).reverse()) {
    const found = name.startsWith(bookCache) && await caches.match(key, { cacheName: name })
    if (found) return found
  }
}

async function bookFile(request: Request, url: URL, key: string) {
  const copy = await copyOf(key)
  if (!copy) return fetch(request)
  if (!copyWillDo(url)) {
    const better = await fetch(request).catch(() => undefined)
    if (better?.ok) return better
  }
  if (!key.endsWith('/file')) return copy
  // PDFs are read a part at a time.
  const whole = await copy.blob()
  const headers = new Headers(copy.headers)
  headers.set('Accept-Ranges', 'bytes')
  const range = byteRange(request.headers.get('Range'), whole.size)
  if (range === null) return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${whole.size}` } })
  const part = range ? whole.slice(range.start, range.end + 1, whole.type) : whole
  headers.set('Content-Length', String(part.size))
  if (range) headers.set('Content-Range', `bytes ${range.start}-${range.end}/${whole.size}`)
  return new Response(part, { status: range ? 206 : 200, headers })
}

worker.addEventListener('fetch', (event) => {
  const { request } = event
  const url = new URL(request.url)
  if (request.method !== 'GET' || url.origin !== location.origin || request.headers.has(keepHeader)) return
  const path = url.pathname
  if (request.mode === 'navigate') {
    if (!/^\/(api|opds|kosync|spike|healthz)(\/|$)/.test(path)) event.respondWith(page(request))
    return
  }
  const key = fileKey(url)
  if (key) event.respondWith(bookFile(request, url, key))
  else if (path.startsWith('/api/fonts/')) event.respondWith(font(request, path))
  else if (appFiles.includes(path)) event.respondWith(appFile(request, path))
})
