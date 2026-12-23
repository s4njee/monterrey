// Sends a file in parts (backlog B11.1): each starts where the last one ended, so a
// dropped connection costs one part at most and the upload goes on by itself.
import { ApiError, api, errorMessage } from './api'

/** An upload as the server knows it. */
export type ServerUpload = {
  id: string
  filename: string
  size: number
  received: number
  partSize?: number
  replaces?: string
}

/** sending; waiting to try again after losing the connection; or the server is adding the book. */
export type UploadPhase = 'sending' | 'waiting' | 'adding'
export type OnUpload = (sent: number, phase: UploadPhase) => void

/** Tells one file from another when the same one is chosen again. */
export const fileKey = (file: File) => `${file.name}|${file.size}|${file.lastModified}`

export const startUpload = (file: File, replaces?: string, signal?: AbortSignal) =>
  api<ServerUpload>('POST', '/api/admin/uploads/parts', { filename: file.name, size: file.size, key: fileKey(file), replaces: replaces ?? '' }, { signal })

/** What the steps below need from the browser; tests give their own. */
export type Transport = {
  /** Sends a part. `received` is how much of the file the server then has. */
  send: (id: string, offset: number, part: Blob, progress: (loaded: number) => void, signal?: AbortSignal) => Promise<{ status: number; received?: number; data: unknown }>
  status: (id: string, signal?: AbortSignal) => Promise<ServerUpload>
  finish: (id: string, signal?: AbortSignal) => Promise<{ id?: string }>
  wait: (ms: number, signal?: AbortSignal) => Promise<void>
}

const aborted = () => new DOMException('Upload cancelled.', 'AbortError')
/** nginx takes 1 MB unless it's told otherwise. */
const SMALLEST = 512 * 1024

/** Whether trying again may work: the connection failed, or a proxy or the server is busy. */
export const passing = (error: unknown) =>
  error instanceof ApiError && (error.status === 0 || error.status === 408 || error.status === 429 || (error.status >= 500 && error.status !== 507))

/** Waits after a failure that may pass: longer each time, up to half a minute. */
const patience = (t: Transport, signal?: AbortSignal) => {
  let failures = 0
  return {
    recover: async (error: unknown, waiting: () => void) => {
      if (!passing(error)) throw error
      waiting()
      await t.wait(Math.min(30_000, 1000 * 2 ** Math.min(failures++, 5)), signal)
    },
    reset: () => { failures = 0 },
  }
}

/** Sends the rest of an upload, and leaves what is done with it to the caller. */
export async function sendBytes(upload: ServerUpload, file: Blob, onProgress: OnUpload, signal?: AbortSignal, t: Transport = browser): Promise<void> {
  let at = upload.received
  let size = upload.partSize || 8 << 20
  const waits = patience(t, signal)
  const recover = (error: unknown) => waits.recover(error, () => onProgress(at, 'waiting'))
  onProgress(at, 'sending')
  /** Asks how much arrived. */
  const resync = async () => {
    for (;;) {
      try {
        at = (await t.status(upload.id, signal)).received
        return
      } catch (error) { await recover(error) }
    }
  }
  while (at < file.size) {
    if (signal?.aborted) throw aborted()
    const from = at
    try {
      const res = await t.send(upload.id, from, file.slice(from, from + size), (loaded) => onProgress(from + Math.min(loaded, size, file.size - from), 'sending'), signal)
      if (res.status >= 200 && res.status < 300 && res.received !== undefined) {
        at = res.received
        waits.reset()
      } else if (res.status === 409 && res.received !== undefined) {
        at = res.received
      } else if (res.status === 413 && size > SMALLEST) {
        size = Math.max(SMALLEST, Math.floor(size / 4)) // a proxy's limit
      } else {
        throw new ApiError(res.status, errorMessage(res.status, res.data, ''))
      }
      onProgress(at, 'sending')
    } catch (error) {
      await recover(error)
      await resync()
      onProgress(at, 'sending')
    }
  }
}

/** Sends the rest of an upload and has it added to the library. Returns the book's id. */
export async function sendParts(upload: ServerUpload, file: Blob, onProgress: OnUpload, signal?: AbortSignal, t: Transport = browser): Promise<string> {
  await sendBytes(upload, file, onProgress, signal, t)
  const waits = patience(t, signal)
  for (;;) {
    if (signal?.aborted) throw aborted()
    onProgress(file.size, 'adding')
    try {
      const { id } = await t.finish(upload.id, signal)
      if (id) return id
    } catch (error) { await waits.recover(error, () => onProgress(file.size, 'waiting')) }
  }
}

/** A part that moves no bytes for this long is given up and sent again. */
const STALLED = 45_000

const browser: Transport = {
  send: (id, offset, part, progress, signal) => new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(aborted())
    const xhr = new XMLHttpRequest()
    const lost = () => new ApiError(0, 'The connection to the server was lost.')
    let cancelled = false
    let timer = setTimeout(() => xhr.abort(), STALLED)
    const cancel = () => { cancelled = true; xhr.abort() }
    const end = () => { clearTimeout(timer); signal?.removeEventListener('abort', cancel) }
    signal?.addEventListener('abort', cancel, { once: true })
    xhr.open('PATCH', `/api/admin/uploads/${id}`)
    xhr.withCredentials = true
    xhr.setRequestHeader('Content-Type', 'application/octet-stream')
    xhr.setRequestHeader('X-Monterrey-CSRF', '1')
    xhr.setRequestHeader('Upload-Offset', String(offset))
    xhr.upload.onprogress = (event) => {
      clearTimeout(timer)
      timer = setTimeout(() => xhr.abort(), STALLED)
      progress(event.loaded)
    }
    xhr.onabort = () => { end(); reject(cancelled ? aborted() : lost()) }
    xhr.onerror = () => { end(); reject(lost()) }
    xhr.onload = () => {
      end()
      let data: { received?: number } = {}
      try { data = xhr.responseText ? JSON.parse(xhr.responseText) : {} } catch { /* a proxy's page */ }
      if (xhr.status === 401) window.dispatchEvent(new Event('monterrey:session-expired'))
      resolve({ status: xhr.status, received: data.received, data })
    }
    xhr.send(part)
  }),
  status: (id, signal) => reach(api('GET', `/api/admin/uploads/${id}`, undefined, { signal })),
  finish: (id, signal) => reach(api('POST', `/api/admin/uploads/${id}/finish`, undefined, { signal })),
  wait: (ms, signal) => new Promise((resolve, reject) => {
    if (signal?.aborted) return reject(aborted())
    const done = () => { clearTimeout(timer); window.removeEventListener('online', done); signal?.removeEventListener('abort', stop); resolve() }
    const stop = () => { clearTimeout(timer); window.removeEventListener('online', done); reject(aborted()) }
    const timer = setTimeout(done, ms)
    window.addEventListener('online', done)
    signal?.addEventListener('abort', stop, { once: true })
  }),
}

/** fetch throws a TypeError when there's no connection; say so the way a part does. */
async function reach<T>(request: Promise<T>): Promise<T> {
  try {
    return await request
  } catch (error) {
    if (error instanceof TypeError) throw new ApiError(0, 'The connection to the server was lost.')
    throw error
  }
}

/** Starts an upload, or goes on with the same file's, and sees it through. */
export async function uploadBook(file: File, onProgress: OnUpload, options: { replaces?: string; signal?: AbortSignal } = {}): Promise<string> {
  return sendParts(await startUpload(file, options.replaces, options.signal), file, onProgress, options.signal)
}
