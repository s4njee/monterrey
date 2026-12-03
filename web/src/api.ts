// Thin client for the Monterrey API (server/api/openapi.yaml).
// The web app uses the session cookie; writes carry the CSRF header the server requires.

export class ApiError extends Error {
  status: number
  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

export async function api<T>(method: string, path: string, body?: unknown, options?: Pick<RequestInit, 'keepalive' | 'signal'>): Promise<T> {
  const file = body instanceof Blob
  const res = await fetch(path, {
    ...options,
    method,
    credentials: 'same-origin',
    headers: {
      ...(body !== undefined ? { 'Content-Type': file ? 'application/octet-stream' : 'application/json' } : {}),
      ...(method !== 'GET' ? { 'X-Monterrey-CSRF': '1' } : {}),
    },
    body: file ? body : body !== undefined ? JSON.stringify(body) : undefined,
  })
  if (res.status === 204) return undefined as T
  const data = await res.json().catch(() => ({}))
  if (!res.ok) {
    if (res.status === 401 && !path.startsWith('/api/auth/')) {
      window.dispatchEvent(new Event('monterrey:session-expired'))
    }
    throw new ApiError(res.status, (data as { error?: string }).error ?? res.statusText)
  }
  return data as T
}

/** Sent and total bytes of an upload, as it goes. */
export type UploadProgress = { loaded: number; total: number }

/**
 * POSTs a file like `api`, reporting progress (fetch can't report it for uploads).
 * Rejects with an `ApiError`, or an `AbortError` DOMException when `signal` aborts.
 */
export function uploadFile<T>(path: string, file: Blob, onProgress: (p: UploadProgress) => void, signal?: AbortSignal): Promise<T> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()
    const aborted = () => reject(new DOMException('Upload cancelled.', 'AbortError'))
    if (signal?.aborted) return aborted()
    signal?.addEventListener('abort', () => xhr.abort(), { once: true })
    xhr.open('POST', path)
    xhr.withCredentials = true
    xhr.setRequestHeader('Content-Type', 'application/octet-stream')
    xhr.setRequestHeader('X-Monterrey-CSRF', '1')
    xhr.upload.onprogress = (event) => onProgress({ loaded: event.loaded, total: event.lengthComputable ? event.total : file.size })
    xhr.onabort = aborted
    xhr.onerror = () => reject(new ApiError(0, 'The connection to the server was lost.'))
    xhr.onload = () => {
      let data: unknown = {}
      try { data = xhr.responseText ? JSON.parse(xhr.responseText) : {} } catch { /* not JSON */ }
      if (xhr.status >= 200 && xhr.status < 300) return resolve(data as T)
      if (xhr.status === 401) window.dispatchEvent(new Event('monterrey:session-expired'))
      reject(new ApiError(xhr.status, (data as { error?: string }).error ?? xhr.statusText))
    }
    xhr.send(file)
  })
}

export type User = {
  id: number
  username: string
  isAdmin: boolean
  disabled: boolean
  createdAt: number
  libraryIds: number[]
}

export type BookSummary = {
  id: string
  format: 'epub' | 'cbz'
  title: string
  subtitle?: string
  authors: string[]
  series?: string
  pageCount: number
  year?: number
  readingDirection: 'ltr' | 'rtl'
  cover: { small: string; medium: string } | null
  state: BookState
}

export type ShelfStatus = 'reading' | 'want' | 'finished'

export type ReadingLocator = {
  href: string
  type: string
  title?: string
  locations?: { position?: number; progression?: number; totalProgression?: number; fragments?: string[] }
}

export type RemoteProgress = {
  locator?: ReadingLocator
  totalProgression: number
  progressUpdatedAt: number
  receivedAt?: number
  deviceName?: string
}

export type BookState = {
  status?: ShelfStatus | ''
  totalProgression: number
  locator?: ReadingLocator
  lastOpenedAt?: number | null
}

export type Chapter = {
  title: string
  href: string
  level: number
  startPosition: number
  pages: number
  state: 'unread' | 'read' | 'current'
}

export type BookDetail = BookSummary & {
  description?: string
  minutesLeft: number
  wordCount: number
  highlights: number
  contents: Chapter[] | null
  file: { name: string; size: number; library: string }
  /** Monterrey Desktop only: where the book is (this computer, the server, or both). */
  desktop?: { local: boolean; server: boolean; downloaded: boolean; serverName: string }
}

export type BookList = { items: BookSummary[]; total: number; nextCursor: string }
export type CollectionSummary = { name: string; books: number }

export function bookPath(id: string) {
  return `/api/books/${encodeURIComponent(id)}`
}

export function detailHref(id: string) {
  return `/books/${encodeURIComponent(id)}`
}

export function readerHref(id: string, options?: { chapter?: Chapter; restart?: boolean; notes?: boolean }) {
  const query = new URLSearchParams()
  if (options?.chapter) {
    query.set('chapter', options.chapter.href)
    if (options.chapter.startPosition > 0) query.set('page', String(options.chapter.startPosition))
  }
  if (options?.restart) query.set('restart', '1')
  if (options?.notes) query.set('notes', '1')
  return `/read/${encodeURIComponent(id)}${query.size ? `?${query}` : ''}`
}

export type Home = {
  continueReading: { book: BookSummary; chapter: string; minutesLeftInChapter: number } | null
  shelf: BookSummary[]
  counts: { reading: number; want: number; finished: number }
  total: number
}

export type AdminLibrary = {
  id: number
  name: string
  root: string
  scanStartedAt?: number
  scanFinishedAt?: number
  scanError?: string
  books: number
  missing: number
  errors: number
  writable?: boolean
}

export type ScanError = { library: string; path: string; error: string; seenAt: number }

export type Device = {
  id: number
  kind: 'device' | 'session'
  name: string
  platform: string
  createdAt: number
  lastUsedAt?: number
  current: boolean
}
