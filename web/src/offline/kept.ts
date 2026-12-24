// Books kept for reading without the server (B12.1): their files are in the browser's cache
// storage, where sw.ts finds them, and what you change meanwhile waits here until the server
// is back. Browsers only allow this over HTTPS, or on the computer the server runs on.
import { useSyncExternalStore } from 'react'
import { api, ApiError, bookPath, setOffline, type BookDetail, type BookState, type User } from '../api'
import { desktop } from '../platform'
import type { PrivateState } from '../private'
import { addChange, afterSending, answerTo, appCache, bookCache, fileKey, fontCache, keepHeader, keptPageWidth,
  publicationFiles, waits, withChanges, type Changes } from './rules'

export type KeptBook = {
  id: string; title: string; authors: string[]; format: string
  /** Which version of the file it is. */
  fingerprint: string
  size: number; keptAt: number
  /** Keeping it was interrupted. */
  partial?: boolean
  /** One the reader keeps private: listed only while that's unlocked (B14.10). */
  private?: boolean
}
type Kept = { user: User; books: KeptBook[] }

const recordKey = 'monterrey.offline'
const changed = 'monterrey:offline-changed'
const changesKey = (user: number) => `monterrey.unsent.${user}`
export const offlinePage = '/offline'

/** Whether this browser can keep books at this address. */
export const canKeep = !desktop && typeof window !== 'undefined' && window.isSecureContext &&
  'serviceWorker' in navigator && 'caches' in window

function read<T>(key: string): T | undefined {
  try { return JSON.parse(localStorage.getItem(key) ?? 'null') as T ?? undefined } catch { return undefined }
}

function write(key: string, value?: unknown) {
  if (value === undefined) localStorage.removeItem(key)
  else localStorage.setItem(key, JSON.stringify(value))
  dispatchEvent(new Event(changed))
}

export const kept = () => canKeep ? read<Kept>(recordKey) : undefined
const keptBook = (id: string) => kept()?.books.find((b) => b.id === id && !b.partial)
/** Who's signed in, once the server has said. */
let me: number | undefined
const changes = (): Changes => {
  const user = me ?? kept()?.user.id
  return user === undefined ? {} : read<Changes>(changesKey(user)) ?? {}
}

function subscribe(tell: () => void) {
  addEventListener(changed, tell)
  addEventListener('storage', tell)
  return () => {
    removeEventListener(changed, tell)
    removeEventListener('storage', tell)
  }
}
const snapshot = () => canKeep ? `${localStorage.getItem(recordKey) ?? ''}` : ''

/** The kept books, as they change here or in another tab. */
export function useKept(): KeptBook[] {
  const json = useSyncExternalStore(subscribe, snapshot)
  return json ? (JSON.parse(json) as Kept).books : []
}

/** How many changes wait for the server. */
export const unsent = () => canKeep ? Object.keys(changes()).length : 0
export const useUnsent = () => useSyncExternalStore(subscribe, unsent)

function saveBook(user: User, book: KeptBook) {
  const now = kept()
  const others = now?.user.id === user.id ? now.books.filter((b) => b.id !== book.id) : []
  write(recordKey, { user, books: [...others, book] } satisfies Kept)
}

// --- Keeping -------------------------------------------------------------------------------------

/** Books being kept in this tab, with how far they are (0 to 1). */
const running = new Map<string, { controller: AbortController; done: number }>()
export const useKeeping = (id: string) => useSyncExternalStore(subscribe, () => running.get(id)?.done)
const tell = () => dispatchEvent(new Event(changed))

const cachesOf = async (id: string) => (await caches.keys()).filter((name) => name.startsWith(`${bookCache}${id}.`))
const jsonPaths = (id: string) => ['', '/progress', '/highlights', '/marks'].map((part) => bookPath(id) + part)

/** Stores a book in this browser. A failed try carries on from where it got to. */
export async function keepBook(id: string, user: User) {
  if (running.has(id)) return
  const controller = new AbortController()
  const { signal } = controller
  running.set(id, { controller, done: 0 })
  tell()
  const at = (done: number) => { running.set(id, { controller, done }); tell() }
  try {
    const get = async (path: string) => {
      const response = await fetch(path, { signal, credentials: 'same-origin', cache: 'no-cache', headers: { [keepHeader]: '1' } })
      if (!response.ok) {
        const said = await response.json().catch(() => undefined) as { error?: string } | undefined
        throw new ApiError(response.status, said?.error ?? `The book couldn’t be kept (HTTP ${response.status}).`)
      }
      return response
    }
    const book = await (await get(bookPath(id))).json() as BookDetail & { fingerprint?: string }
    const fingerprint = book.fingerprint ?? ''
    const record: KeptBook = { id, title: book.title, authors: book.authors, format: book.format, fingerprint,
      size: 0, keptAt: Date.now() }
    // An older server keeps nothing private.
    const hidden = await api<PrivateState>('GET', `/api/me/private?of=${id}`)
      .then((answer) => answer.private?.includes(id) || undefined, () => undefined)
    // The app itself, and the worker that opens it.
    await navigator.serviceWorker.register('/sw.js', { updateViaCache: 'none' })
    void navigator.storage?.persist?.().catch(() => {})
    const before = keptBook(id)
    if (!before) saveBook(user, { ...record, partial: true, private: hidden })
    const name = `${bookCache}${id}.${fingerprint}`
    const cache = await caches.open(name)

    const files: string[] = []
    if (book.format === 'epub') {
      const manifest = new URL(`${bookPath(id)}/pub/manifest.json`, location.origin).href
      const response = await get(manifest)
      files.push(manifest, ...publicationFiles(await response.json(), manifest))
    } else {
      const pages = await (await get(`${bookPath(id)}/pages`)).json() as { readingOrder?: unknown[] }
      await cache.put(`${bookPath(id)}/pages`, Response.json(pages))
      if (book.format === 'pdf') files.push(`${bookPath(id)}/file`)
      else for (let i = 0; i < book.pageCount; i++) files.push(`${bookPath(id)}/pages/${i}?w=${keptPageWidth}`)
    }
    if (book.cover) files.push(book.cover.medium)

    let size = 0
    let finished = 0
    const total = files.length
    const next = async (): Promise<void> => {
      const file = files.pop()
      if (!file) return
      const key = fileKey(new URL(file, location.origin))!
      const had = await cache.match(key)
      if (had) size += Number(had.headers.get('Content-Length') ?? 0)
      else {
        let response
        try { response = await get(file) } catch (error) {
          // A manifest can name files the book doesn't have; the reader does without them too.
          if (!(error instanceof ApiError) || error.status !== 404 || !key.includes('/pub/')) throw error
        }
        if (response) {
          const length = Number(response.headers.get('Content-Length') ?? 0)
          const body = await bytesOf(response, (n) => { if (length) at((finished + Math.min(n / length, 1)) / total) })
          size += body.size
          const headers = new Headers(response.headers)
          headers.delete('Content-Encoding')
          headers.set('Content-Length', String(body.size))
          await cache.put(key, new Response(body, { headers }))
        }
      }
      at(++finished / total)
      return next()
    }
    await Promise.all(Array.from({ length: 4 }, next))
    for (const path of jsonPaths(id)) await cache.put(path, Response.json(await (await get(path)).json()))
    // Without the app's own files the book couldn't be opened.
    await appKept(signal)
    signal.throwIfAborted()
    saveBook(user, { ...record, size, private: hidden })
    for (const old of await cachesOf(id)) if (old !== name) await caches.delete(old)
  } catch (error) {
    controller.abort()
    if (error instanceof DOMException && error.name === 'QuotaExceededError') {
      throw new Error('This browser has no room for the book. Remove another one first.', { cause: error })
    }
    throw error
  } finally {
    running.delete(id)
    tell()
  }
}

async function bytesOf(response: Response, seen: (bytes: number) => void) {
  if (!response.body) return response.blob()
  let n = 0
  const counted = response.body.pipeThrough(new TransformStream<Uint8Array, Uint8Array>({
    transform(chunk, out) { seen(n += chunk.length); out.enqueue(chunk) },
  }))
  return new Response(counted, { headers: { 'Content-Type': response.headers.get('Content-Type') ?? '' } }).blob()
}

function appKept(signal: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    const failed = () => reject(new Error('Cafe itself couldn’t be kept in this browser. Try again.'))
    signal.addEventListener('abort', failed, { once: true })
    const timer = setTimeout(failed, 120_000)
    navigator.serviceWorker.getRegistration().then((registration) => {
      const installing = registration?.installing
      installing?.addEventListener('statechange', () => { if (installing.state === 'redundant') failed() })
    }, failed)
    void navigator.serviceWorker.ready.then(() => { clearTimeout(timer); resolve() })
  })
}

export const stopKeeping = (id: string) => running.get(id)?.controller.abort()

export async function removeKept(id: string) {
  stopKeeping(id)
  const now = kept()
  if (!now) return
  const books = now.books.filter((b) => b.id !== id)
  write(recordKey, { ...now, books } satisfies Kept)
  for (const name of await cachesOf(id)) await caches.delete(name)
  if (!books.length) await removeApp()
}

async function removeApp() {
  for (const registration of await navigator.serviceWorker.getRegistrations()) await registration.unregister()
  for (const name of await caches.keys()) {
    if (name.startsWith(appCache) || name.startsWith(bookCache) || name === fontCache) await caches.delete(name)
  }
}

/** Signing out, or someone else signing in: the books go, and so does the list of them. */
export async function removeAllKept() {
  if (!canKeep || !kept()) return
  for (const id of running.keys()) stopKeeping(id)
  write(recordKey)
  await removeApp()
}

// --- Without the server --------------------------------------------------------------------------

const bookOf = (path: string) => /^\/api\/books\/([\w-]+)(\/|$)/.exec(path)?.[1]

async function saved(path: string) {
  const id = bookOf(path)
  const name = id && keptBook(id) && `${bookCache}${id}.${keptBook(id)!.fingerprint}`
  const response = name && await caches.match(path, { cacheName: name })
  return response ? { name, value: await response.json() as unknown } : undefined
}

/** Learns from the server which of the kept books are private. */
export async function markPrivate() {
  const ids = kept()?.books.map((b) => b.id)
  if (!ids?.length) return
  const answer = await api<PrivateState>('GET', `/api/me/private?of=${ids.join()}`)
  const now = kept()
  if (!now) return
  const books = now.books.map((b) => ids.includes(b.id) ? { ...b, private: answer.private?.includes(b.id) || undefined } : b)
  if (books.some((b, i) => b.private !== now.books[i].private)) write(recordKey, { ...now, books } satisfies Kept)
}

/** Changes to the saved answers, one after another. */
let writing: Promise<unknown> = Promise.resolve()

function remember(method: string, path: string, value: unknown) {
  const change = waits(method, path)
  const list = change?.id && change.kind !== 'words' ? `${bookPath(change.book)}/${change.kind}` : undefined
  if (list) {
    writing = writing.then(async () => {
      const now = await saved(list)
      if (!now) return
      const item = value as { id: string }
      const items = [...(now.value as { id: string }[]).filter((i) => i.id !== item.id), item]
      await (await caches.open(now.name!)).put(list, Response.json(items))
    }).catch(() => {})
  } else if (method === 'PUT' && change?.kind === 'progress') remember('GET', path, value)
  else if (method === 'PUT' && change?.kind === 'state') {
    writing = writing.then(async () => {
      const now = await saved(bookPath(change.book))
      if (!now) return
      const detail = now.value as BookDetail
      await (await caches.open(now.name!)).put(bookPath(change.book), Response.json({ ...detail, state: { ...detail.state, ...value as BookState } }))
    }).catch(() => {})
  } else if (method === 'GET') {
    writing = writing.then(async () => {
      const now = await saved(path)
      if (now) await (await caches.open(now.name!)).put(path, Response.json(value))
    }).catch(() => {})
  }
}

if (canKeep) {
  setOffline({
    holds: (path) => { const id = bookOf(path); return Boolean(id && keptBook(id)) },
    saw: remember,
    async instead(method, path, body) {
      if (method === 'GET') {
        await writing
        const found = await saved(path)
        return found && { value: withChanges(path, found.value, changes()) }
      }
      const change = waits(method, path)
      const user = kept()?.user.id
      if (!change || user === undefined || !keptBook(change.book)) return
      const all = addChange(changes(), path, body as Record<string, unknown>, Date.now())
      write(changesKey(user), all)
      const detail = change.kind === 'state' ? (await saved(bookPath(change.book)))?.value as BookDetail | undefined : undefined
      return { value: answerTo(all[path], detail?.state) }
    },
  })
}

let sending: Promise<void> | undefined

/** Sends what waited, oldest first. What can't be sent now stays. */
export function sendChanges() {
  return sending ??= (async () => {
    const user = me ?? kept()?.user.id
    if (user === undefined) return
    const key = changesKey(user)
    const waiting = Object.entries(changes()).sort(([, a], [, b]) => a.body.updatedAt - b.body.updatedAt)
    for (const [path, change] of waiting) {
      if (change.retryAt > Date.now()) continue
      const response = await fetch(path, { method: 'PUT', credentials: 'same-origin', body: JSON.stringify(change.body),
        headers: { 'Content-Type': 'application/json', 'X-Monterrey-CSRF': '1' } })
      const next = afterSending(change, response.status, Date.now())
      if (next === 'stop') return
      if (next === 'sent') remember('PUT', path, await response.json())
      const now = read<Changes>(key) ?? {}
      // It may have changed again while it was sent.
      if (now[path]?.body.updatedAt !== change.body.updatedAt) continue
      if (next === 'sent') delete now[path]
      else now[path] = next
      write(key, Object.keys(now).length ? now : undefined)
    }
  })().catch(() => {}).finally(() => { sending = undefined })
}

/** The server can be reached and this is who's signed in: sends what waited, then sees to the copies. */
export async function backOnline(user: User) {
  if (!canKeep) return
  me = user.id
  const now = kept()
  if (now && now.user.id !== me) await removeAllKept()
  else if (now) write(recordKey, { ...now, user } satisfies Kept)
  await Promise.race([sendChanges(), new Promise((resolve) => setTimeout(resolve, 3000))])
  void refresh(user)
}

let refreshedAt = 0

/** Brings the copies up to date, at most once an hour. */
async function refresh(user: User) {
  if (Date.now() - refreshedAt < 3_600_000) return
  refreshedAt = Date.now()
  for (const book of kept()?.books ?? []) {
    if (book.partial) continue
    try {
      const detail = await api<BookDetail & { fingerprint?: string }>('GET', bookPath(book.id))
      if ((detail.fingerprint ?? '') !== book.fingerprint) await keepBook(book.id, user)
      else for (const path of jsonPaths(book.id).slice(1)) await api('GET', path)
    } catch (error) {
      if (!(error instanceof ApiError)) return
      // It left the library, or this reader's part of it.
      if (error.status === 404 || error.status === 403) await removeKept(book.id)
    }
  }
}
