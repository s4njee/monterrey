// Thin client for the Monterrey API (server/api/openapi.yaml).
// The web app uses the session cookie; writes carry the CSRF header the server requires.

import { serverAway } from './offline/rules'

export class ApiError extends Error {
  status: number
  /** The rest of the server's answer, when it had one. */
  data?: unknown
  constructor(status: number, message: string, data?: unknown) {
    super(message)
    this.status = status
    this.data = data
  }
}

/** Books kept for offline (offline/kept.ts), which answer when the server can't be reached. */
type Offline = {
  /** Whether there's a copy to go on with, so a slow server isn't waited for. */
  holds(path: string): boolean
  instead(method: string, path: string, body?: unknown): Promise<{ value: unknown } | undefined>
  saw(method: string, path: string, value: unknown): void
}
let offline: Offline | undefined
export const setOffline = (books: Offline) => { offline = books }
const patience = 8000

export async function api<T>(method: string, path: string, body?: unknown, options?: Pick<RequestInit, 'keepalive' | 'signal'>): Promise<T> {
  if (!offline?.holds(path)) return request<T>(method, path, body, options)
  let slow: ReturnType<typeof setTimeout> | undefined
  try {
    const answer = request<T>(method, path, body, options)
    const value = await (method !== 'GET' ? answer : Promise.race([answer, new Promise<never>((_, reject) => {
      slow = setTimeout(() => reject(new TypeError('The server didn’t answer in time.')), patience)
    })]))
    offline.saw(method, path, value)
    return value
  } catch (error) {
    if (options?.signal?.aborted || (error instanceof ApiError ? !serverAway(error.status) : !(error instanceof TypeError))) throw error
    const kept = await offline.instead(method, path, body)
    if (!kept) throw error
    return kept.value as T
  } finally {
    clearTimeout(slow)
  }
}

async function request<T>(method: string, path: string, body?: unknown, options?: Pick<RequestInit, 'keepalive' | 'signal'>): Promise<T> {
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
    if ((res.status === 423 || res.status === 507) && window.__MONTERREY_DESKTOP__ && !path.startsWith('/api/local/profile')) {
      window.dispatchEvent(new Event('monterrey:profile-check'))
    }
    if (res.status === 401 && !path.startsWith('/api/auth/')) {
      window.dispatchEvent(new Event('monterrey:session-expired'))
    }
    throw new ApiError(res.status, errorMessage(res.status, data, res.statusText), data)
  }
  return data as T
}

/**
 * The message for a failed request. The server sends JSON errors; a proxy in front of it
 * (Caddy, a Cloudflare Tunnel) sends its own HTML pages, and over HTTP/2 there's no status
 * text either, so those get a message of their own.
 */
export function errorMessage(status: number, data: unknown, statusText: string) {
  const error = (data as { error?: unknown } | null)?.error
  if (typeof error === 'string' && error) return error
  if (status === 413) return 'This file is too large to send through the connection to the server. Copy it into the server\'s books folder instead.'
  if (serverAway(status))
    return 'The server isn\'t reachable right now. Try again in a minute.'
  return statusText || `The request failed (HTTP ${status}).`
}

/** Sent and total bytes of an upload, as it goes. */
export type UploadProgress = { loaded: number; total: number }

/**
 * POSTs a file like `api`, reporting progress (fetch can't report it for uploads).
 * Rejects with an `ApiError`, or an `AbortError` DOMException when `signal` aborts.
 */
export function uploadFile<T>(path: string, file: Blob, onProgress: (p: UploadProgress) => void, signal?: AbortSignal, method = 'POST'): Promise<T> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()
    const aborted = () => reject(new DOMException('Upload cancelled.', 'AbortError'))
    if (signal?.aborted) return aborted()
    signal?.addEventListener('abort', () => xhr.abort(), { once: true })
    xhr.open(method, path)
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
      reject(new ApiError(xhr.status, errorMessage(xhr.status, data, xhr.statusText)))
    }
    xhr.send(file)
  })
}

/** What a reader may do and see (B14.2). An admin may do everything. */
export type Access = {
  /** Libraries they can see; empty for all. */
  libraryIds: number[]
  canDownload: boolean
  canUpload: boolean
  canEdit: boolean
  /** Books rated for older readers are hidden; null for no limit. */
  maxAge: number | null
  /** With maxAge, books without a rating are hidden too. */
  hideUnrated: boolean
}

/** A link for a new reader that nobody has used yet. The link itself is only given once, as `invite`. */
export type Invite = Access & { id: number; note: string; createdAt: number; expiresAt: number; invite?: string }

export type User = Partial<Access> & {
  id: number
  username: string
  isAdmin: boolean
  disabled: boolean
  createdAt: number
  libraryIds: number[]
  /** They haven't chosen a password yet (B11.7). */
  invited?: boolean
  /** Signing in asks for a code from an authenticator app (B14.3). */
  twoFactor?: boolean
}

/** How the user signs in (B14.3). */
export type SignInOptions = {
  /** Whether they have a password: someone who only uses single sign-on doesn't. */
  password: boolean
  twoFactor: boolean
  recoveryCodes: number
  /** The provider's name, or "" when the server has none. */
  singleSignOn: string
  identities: { id: number; name: string; createdAt: number }[]
}

export type BookSummary = {
  id: string
  pdfLocked?: boolean
  /** images: a folder of images, read as a comic in a Comics or Manga library. */
  format: 'epub' | 'pdf' | 'cbz' | 'cbr' | 'cb7' | 'cbt' | 'images'
  title: string
  subtitle?: string
  authors: string[]
  series?: string
  /** Its place in the series: a chapter, else a volume, else an issue number. */
  seriesIndex?: number
  /** The series' record, for its page (B10.1). */
  seriesId?: string
  volume?: number
  chapter?: number
  /** An annual, one-shot or extra, listed apart. */
  special?: boolean
  /** The library the book is in. */
  libraryId?: number
  tags?: string[]
  /** The language it's written in, such as en, when known. */
  language?: string
  metadataEdited?: boolean
  pageCount: number
  year?: number
  /** A comic's cover month (1–12), when known. */
  month?: number
  readingDirection: 'ltr' | 'rtl'
  /** "fixed" for a pre-paginated EPUB: pages, not text that reflows. */
  layout?: 'fixed'
  cover: { small: string; medium: string } | null
  state: BookState
  textMatches?: TextMatch[]
  /** Present while Monterrey Desktop inspects a local PDF or after an import error. */
  pdfImport?: { state: 'pending' } | { state: 'failed'; message: string }
  /** The book is listed here, but can't be read in this client. */
  readingUnavailable?: string
}

export type ShelfStatus = 'reading' | 'want' | 'finished' | 'stopped'

export type ReadingLocator = {
  href: string
  type: string
  title?: string
  locations?: { position?: number; progression?: number; totalProgression?: number; fragments?: string[] }
  text?: { before?: string; highlight?: string; after?: string }
}

export type TextMatch = {
  snippet: { before?: string; highlight: string; after?: string }
  locator: ReadingLocator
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

/** A comic's people, characters and tags from ComicInfo.xml (B8.13). */
export type Credits = Partial<Record<
  'writers' | 'pencillers' | 'inkers' | 'colorists' | 'letterers' | 'coverArtists' | 'editors' | 'translators'
  | 'characters' | 'teams' | 'locations' | 'storyArcs' | 'genres' | 'tags', string[]>>
  & { imprint?: string; ageRating?: string; web?: string }

export type BookDetail = BookSummary & {
  description?: string
  publisher?: string
  credits?: Credits
  minutesLeft: number
  /** The reading speed the times are counted with; an older server doesn't say. */
  wordsPerMinute?: number
  /** A PDF's page numbers as printed, one per page, when they differ from 1, 2, 3 (B4.1). */
  pageLabels?: string[]
  wordCount: number
  highlights: number
  contents: Chapter[] | null
  /** source: the original's name, for a book converted to EPUB (B11.4, B11.5). */
  file: { name: string; size: number; library: string; path?: string; source?: string }
  /** Monterrey Desktop only: where the book is (this computer, the server, or both). */
  desktop?: { local: boolean; server: boolean; downloaded: boolean; serverName: string }
  /** A comic read from another server's catalog, not a book of the library (B13.4). `back`
   * is the catalog's page it was opened from. */
  stream?: { name: string; back: string; canKeep: boolean; kavita?: boolean }
  /** The Kavita catalog it was downloaded from, by name (B13.8). */
  kavita?: string
}

export type BookList = { items: BookSummary[]; total: number; nextCursor: string }

export type SeriesSummary = {
  id: string
  name: string
  libraryId?: number
  library: string
  kind: LibraryKind
  books: number
  finished: number
  started: number
  progression: number
  firstYear?: number
  lastYear?: number
  updatedAt: number
  lastOpenedAt?: number
  readingDirection: 'ltr' | 'rtl'
  cover: { small: string; medium: string } | null
  /** Books added since you last looked, in a series you read (B10.14). */
  new?: number
}
export type SeriesDetail = SeriesSummary & {
  /** False on the desktop when the server has no such series. */
  server?: boolean
  description?: string
  /** The book to go on with, null when all are finished. */
  continue: BookSummary | null
  items: BookSummary[]
}
/** `others`: how many books the filters find that are in no series; an older server doesn't say. */
export type SeriesList = { items: SeriesSummary[]; total: number; others?: number; nextCursor: string }
export type CollectionSummary = { name: string; books: number }
/** GET /api/libraries: the libraries the signed-in reader can see. */
export type LibrarySummary = {
  id: number
  name: string
  books: number
  kind: LibraryKind
  /** The library's own cover, if an admin gave it one. */
  cover?: { small: string; medium: string } | null
}

/** How many comics a listing holds in each decade (1960 = 1960–1969), and how many are undated. */
export type Decades = { decades: { decade: number; count: number }[]; undated: number }

export function bookPath(id: string) {
  return `/api/books/${encodeURIComponent(id)}`
}

/**
 * `order` is the listing the book is opened from, as a query string ("decade=1960"),
 * for what to read next (B10.2). Without one it's the book's series.
 */
export function detailHref(id: string, order?: string) {
  return `/books/${encodeURIComponent(id)}${order ? `?${new URLSearchParams({ in: order })}` : ''}`
}

export function seriesPath(id: string) {
  return `/api/series/${encodeURIComponent(id)}`
}

export function seriesHref(id: string) {
  return `/series/${encodeURIComponent(id)}`
}

/** The order the book at this address was opened from. */
export function openedIn(search = location.search) {
  return new URLSearchParams(search).get('in') ?? ''
}

/** For links that a plain click follows without loading the page again. */
export function navigate(path: string) {
  history.pushState(null, '', path)
  dispatchEvent(new PopStateEvent('popstate'))
}

export function readerHref(id: string, options?: { chapter?: Chapter; page?: number; restart?: boolean; notes?: boolean; locator?: ReadingLocator; order?: string }) {
  const query = new URLSearchParams()
  if (options?.order) query.set('in', options.order)
  if (options?.chapter) {
    query.set('chapter', options.chapter.href)
    if (options.chapter.startPosition > 0) query.set('page', String(options.chapter.startPosition))
  }
  if (options?.page) query.set('page', String(options.page))
  if (options?.restart) query.set('restart', '1')
  if (options?.notes) query.set('notes', '1')
  const anchor = options?.locator ? `#${new URLSearchParams({ loc: JSON.stringify(options.locator) })}` : ''
  return `/read/${encodeURIComponent(id)}${query.size ? `?${query}` : ''}${anchor}`
}

export type Home = {
  continueReading: { book: BookSummary; chapter: string; minutesLeftInChapter: number } | null
  shelf: BookSummary[]
  counts: { reading: number; want: number; finished: number }
  total: number
}

/** Sets reading defaults: a Manga library's comics read right to left (SRV-8). */
export type LibraryKind = 'books' | 'comics' | 'manga'

/** The formats a library can list. */
export type LibraryFormat = 'epub' | 'pdf' | 'cbz' | 'cbr' | 'cb7' | 'cbt' | 'images' | 'kindle' | 'text'

/** A library's settings in Admin besides its name, folders and kind, like Kavita's. */
export type LibrarySettings = {
  /** The formats it lists; empty lists every format. */
  formats: LibraryFormat[]
  /** Patterns of files and folders the scan skips. */
  exclude: string[]
  /** File changes start a scan; periodic scans run either way. */
  watch: boolean
  /** Its books are on Home's shelf. */
  onHome: boolean
  /** A search of every library looks in it. */
  inSearch: boolean
  /** Seconds between scans; -1 follows the server's setting, 0 never. */
  scanInterval: number
}

export type AdminLibrary = LibrarySettings & {
  id: number
  name: string
  root: string
  /** The library's folders. */
  folders: string[]
  /** env: set in MONTERREY_LIBRARIES, so its name and folders can't change here; web: added in Admin. */
  source: 'env' | 'web'
  kind: LibraryKind
  /** When its own cover was last set; absent without one. */
  coverAt?: number
  scanStartedAt?: number
  scanFinishedAt?: number
  scanError?: string
  books: number
  missing: number
  errors: number
  /** Comics with no cover date. */
  undated: number
  /** Copies of a comic issue listed once, under another copy. */
  duplicates: number
  writable?: boolean
  /** Present while the library is being scanned. */
  scan?: ScanProgress
}

/** GET /api/admin/folders: one folder of the books folder, for picking a library (SRV-2). */
export type FolderListing = {
  root: string
  path: string
  parent?: string
  books: number
  /** The library this folder is in or holds. */
  library?: string
  folders: { name: string; path: string; books: number; folders: number; library?: string }[]
  more?: boolean
}

/** How far a running scan has got: finding files, then reading new and changed ones. */
export type ScanProgress = { phase: 'finding' | 'listing' | 'reading'; found: number; read: number; total: number }

/** GET /api/admin/libraries/{id}/undated */
export type UndatedComic = { id: string; title: string; path: string; part?: string }

export type ScanError = { libraryId: number; library: string; path: string; error: string; seenAt: number }

export type BackupInfo = { name: string; size: number; createdAt: number }

/** GET /api/admin/status: the admin page's Server section. */
export type ServerStatus = {
  version: string
  /** The short commit hash the server was built from; empty in a local build. */
  commit: string
  startedAt: number
  schema: number
  databaseSize: number
  minFree: number
  disks: { name: string; path: string; free: number; total: number; low: boolean }[]
  pageCache: { size: number; limit: number }
  backups: {
    dir: string
    interval: number
    keep: number
    count: number
    last: BackupInfo | null
    lastError?: string
    stale: boolean
  } | null
  /** Copying backups off the machine (B1.10); null or missing when it isn't set up. */
  copies?: { last?: number; error?: string } | null
  /** Newer releases of the server (B1.8). */
  update?: UpdateStatus | null
  totals: {
    libraries: number
    books: number
    missing: number
    unreadable: number
    bytes: number
    readers: number
    admins: number
    devices: number
    browsers: number
  }
  warnings: string[]
}

export type UpdateStatus = {
  /** Whether the server asks GitHub once a day. */
  check: boolean
  /** MONTERREY_UPDATE_CHECK=false decided that. */
  fixed?: boolean
  newer: { version: string; page: string; notes: string; publishedAt?: string } | null
}

/** GET /api/admin/tasks: the server's housekeeping (B14.1). */
export type ServerTask = {
  id: string
  kind: 'scan' | 'backup' | 'copy' | 'covers' | 'search' | 'cache' | 'updates'
  library?: string
  /** Seconds between runs; 0 runs only when it's started. */
  every: number
  watch?: boolean
  last?: { startedAt: number; tookMs?: number; error?: string }
  next?: number
  running?: { startedAt: number; done: number; total: number }
}

/** A line of the server's log; what else it holds depends on the message. */
export type LogLine = { time?: string; level?: string; msg?: string; [field: string]: unknown }

export type Device = {
  id: number
  kind: 'device' | 'session'
  name: string
  platform: string
  /** opds: the catalog only; read and write: a script's token. Absent for apps and browsers. */
  scope?: 'opds' | 'read' | 'write'
  createdAt: number
  lastUsedAt?: number
  current: boolean
}
