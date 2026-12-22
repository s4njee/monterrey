// The books being uploaded, kept outside the page so leaving Admin doesn't stop them,
// and in the browser's storage so a reload goes on with them (backlog B11.1).
import { useSyncExternalStore } from 'react'
import { api } from '../api'
import { sendParts, startUpload, type ServerUpload, type UploadPhase } from '../uploadParts'

export type UploadResult = { name: string; id: string } | { name: string; error: string }

type Queued = { file: File; upload?: ServerUpload }

export type UploadProgress = {
  name: string
  index: number
  count: number
  sent: number
  total: number
  /** Bytes per second over the last few seconds, once known. */
  rate?: number
  phase: UploadPhase
}

export type UploadQueueState = {
  progress?: UploadProgress
  results: UploadResult[]
  /** Unfinished uploads whose files this browser doesn't have: choosing them again goes on with them. */
  stopped: ServerUpload[]
}

let state: UploadQueueState = { results: [], stopped: [] }
const listeners = new Set<() => void>()
function set(change: Partial<UploadQueueState>) {
  state = { ...state, ...change }
  for (const listener of listeners) listener()
}

export const useUploadQueue = () =>
  useSyncExternalStore((l) => { listeners.add(l); return () => { listeners.delete(l) } }, () => state)

let queue: Queued[] = []
let running = false
let cancel: AbortController | undefined
let added: () => void = () => {}

/** Tells the page when a book arrived. */
export function onUploaded(fn: () => void) { added = fn }

/** Adds files to the queue and sends them, one after another. */
export async function uploadBooks(files: File[]) {
  if (!files.length) return
  if (!running) set({ results: [] })
  const items = files.map((file): Queued => ({ file }))
  queue.push(...items)
  void run()
  // Every file is announced at once, so a reload knows the ones still to come.
  for (const item of items) {
    try {
      item.upload ??= await startUpload(item.file)
      if (queue.includes(item)) await keep(item.upload.id, item.file, items.reduce((n, i) => n + i.file.size, 0))
    } catch { /* it says so when its turn comes */ }
  }
}

/** Stops everything and removes what was sent. */
export function cancelUploads() {
  const waiting = queue
  queue = []
  cancel?.abort()
  for (const { upload } of waiting) if (upload) void remove(upload.id)
}

/** Removes an unfinished upload from the server. */
export async function forgetUpload(id: string) {
  set({ stopped: state.stopped.filter((u) => u.id !== id) })
  await remove(id)
}

async function remove(id: string) {
  void drop(id)
  await api('DELETE', `/api/admin/uploads/${id}`).catch(() => {})
}

/** Goes on with what a reload interrupted, and finds what other browsers left. */
export async function resumeUploads() {
  if (running) return
  const { items } = await api<{ items: ServerUpload[] }>('GET', '/api/admin/uploads')
  const mine = new Map(await kept())
  for (const id of mine.keys()) if (!items.some((u) => u.id === id)) void drop(id)
  if (running) return
  const books = items.filter((u) => !u.replaces)
  const resumed = books.flatMap((upload): Queued[] => {
    const file = mine.get(upload.id)
    return file ? [{ file, upload }] : []
  })
  set({ stopped: books.filter((u) => !mine.has(u.id) && u.received > 0) })
  if (!resumed.length) return
  resumed.sort((a, b) => Number(b.upload!.received > 0) - Number(a.upload!.received > 0)) // the one under way first
  queue.push(...resumed)
  void run()
}

async function run() {
  if (running) return
  running = true
  const work = async () => {
    // Recent [time, bytes sent] samples, for the speed and time left.
    let samples: [number, number][] = []
    let done = 0
    let index = 0
    for (let item = queue[0]; item; item = queue[0]) {
      cancel = new AbortController()
      const { file } = item
      const show = (sent: number, phase: UploadPhase) => {
        // Uploads a reload interrupted have some of their bytes there already.
        const all = done + sent + queue.reduce((sum, q) => sum + (q === item ? 0 : q.upload?.received ?? 0), 0)
        const now = performance.now()
        if (phase === 'waiting') samples = []
        else samples.push([now, all])
        while (samples.length > 2 && now - samples[0][0] > 5000) samples.shift()
        const [t0, b0] = samples[0] ?? [now, all]
        const rate = now - t0 > 1000 && all > b0 ? ((all - b0) * 1000) / (now - t0) : undefined
        set({
          progress: {
            name: file.name, index, count: index + queue.length, phase, rate, sent: all,
            total: done + queue.reduce((sum, q) => sum + q.file.size, 0),
          },
        })
      }
      show(item.upload?.received ?? 0, 'sending')
      let result: UploadResult
      try {
        item.upload ??= await startUpload(file, undefined, cancel.signal)
        set({ stopped: state.stopped.filter((u) => u.id !== item.upload?.id) })
        const id = await sendParts(item.upload, file, show, cancel.signal)
        result = { name: file.name, id }
        void drop(item.upload.id)
      } catch (error) {
        const stopped = error instanceof DOMException && error.name === 'AbortError'
        result = { name: file.name, error: stopped ? 'Cancelled.' : error instanceof Error ? error.message : 'Upload failed.' }
        if (item.upload) void drop(item.upload.id)
      }
      if (queue[0] === item) queue.shift()
      done += file.size
      index++
      set({ results: [...state.results, result] })
      if ('id' in result) added()
    }
    set({ progress: undefined })
  }
  try {
    // Two tabs sending the same file would keep interrupting each other.
    if (navigator.locks) await navigator.locks.request('monterrey-uploads', { ifAvailable: true }, async (lock) => {
      if (lock) return work()
      queue = []
      set({ results: [{ name: 'Another tab', error: 'is uploading books already.' }] })
    })
    else await work()
  } finally {
    running = false
    cancel = undefined
  }
  if (queue.length) void run()
}

// --- Files kept for a reload --------------------------------------------------------

/** The browser copies the files it keeps, so a very large batch isn't: it is chosen again instead. */
const MOST_KEPT = 2 * 1024 ** 3

function store<T>(mode: IDBTransactionMode, act: (files: IDBObjectStore) => IDBRequest<T>): Promise<T | undefined> {
  return new Promise((resolve) => {
    if (typeof indexedDB === 'undefined') return resolve(undefined)
    const open = indexedDB.open('monterrey-uploads', 1)
    open.onupgradeneeded = () => { open.result.createObjectStore('files') }
    open.onerror = () => resolve(undefined)
    open.onsuccess = () => {
      const db = open.result
      try {
        const tx = db.transaction('files', mode)
        const request = act(tx.objectStore('files'))
        tx.oncomplete = () => { db.close(); resolve(request.result) }
        tx.onerror = tx.onabort = () => { db.close(); resolve(undefined) } // no room, or a private window
      } catch { db.close(); resolve(undefined) }
    }
  })
}

const keep = async (id: string, file: File, batch: number) => { if (batch <= MOST_KEPT) await store('readwrite', (s) => s.put(file, id)) }
const drop = (id: string) => store('readwrite', (s) => s.delete(id))
async function kept(): Promise<[string, File][]> {
  const [ids, files] = await Promise.all([store('readonly', (s) => s.getAllKeys()), store('readonly', (s) => s.getAll())])
  return ids && files && ids.length === files.length ? ids.map((id, i) => [String(id), files[i] as File]) : []
}
