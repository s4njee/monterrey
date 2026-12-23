// What reading without the server needs to know (B12.1), shared by the page (kept.ts) and the
// service worker (sw.ts), and free of browser APIs so it can be tested.

/** Pages of kept comics are stored this wide at most. */
export const keptPageWidth = 2048
/** On requests that must reach the server even when there's a copy. */
export const keepHeader = 'X-Cafe-Keep'
export const appCache = 'cafe-app-'
export const bookCache = 'cafe-book-'
export const fontCache = 'cafe-fonts'

/** A path spelled one way, however its characters were encoded. */
function plainPath(path: string) {
  return path.split('/').map((part) => {
    try { return encodeURIComponent(decodeURIComponent(part)) } catch { return part }
  }).join('/')
}

/** Where a book's file is stored, for the files that open without the server. */
export function fileKey(url: URL): string | undefined {
  const path = /^\/api\/books\/[\w-]+\/(?:pub\/.+|pages\/\d+|file|cover)$/.test(url.pathname) && plainPath(url.pathname)
  if (!path || (path.endsWith('/file') && url.searchParams.has('as'))) return
  return path
}

/** Whether the stored copy will do while the server can be reached too. */
export function copyWillDo(url: URL) {
  if (url.pathname.endsWith('/cover')) return false
  return Number(url.searchParams.get('w') ?? 0) <= keptPageWidth || !/\/pages\/\d+$/.test(url.pathname)
}

/** The bytes a Range header asks for of a file, or null when they aren't in it. */
export function byteRange(header: string | null, size: number): { start: number; end: number } | null | undefined {
  const m = /^bytes=(\d*)-(\d*)$/.exec(header ?? '')
  if (!m || (!m[1] && !m[2])) return // the whole file
  const start = m[1] ? Number(m[1]) : Math.max(0, size - Number(m[2]))
  const end = m[1] && m[2] ? Math.min(Number(m[2]), size - 1) : size - 1
  return start <= end && start < size ? { start, end } : null
}

/** Statuses of a proxy whose server is away. */
export const serverAway = (status: number) => status === 502 || status === 503 || status === 504 || (status >= 520 && status <= 530)

// --- Changes made while away ---------------------------------------------------------------------

type Json = Record<string, unknown>
/** A change that hasn't reached the server. There's one for each path: a newer one takes its place. */
export type Change = { book: string; kind: string; id: string; body: Json & { updatedAt: number }; tries: number; retryAt: number }
export type Changes = Record<string, Change>

/** The changes that can wait: those the server dates by their own time, so the newest wins there. */
export function waits(method: string, path: string) {
  const m = method === 'PUT' && /^\/api\/books\/([\w-]+)\/(progress|state|highlights|marks|words)(?:\/([^/]+))?$/.exec(path)
  if (!m || (m[2] === 'progress' || m[2] === 'state') !== (m[3] === undefined)) return
  return { book: m[1], kind: m[2], id: m[3] ? decodeURIComponent(m[3]) : '' }
}

export function addChange(changes: Changes, path: string, body: Json, now: number): Changes {
  const what = waits('PUT', path)
  if (!what) return changes
  const old = changes[path]?.body
  const updatedAt = typeof body.updatedAt === 'number' ? body.updatedAt : now
  // A place read earlier can be sent after a newer one.
  if (what.kind !== 'state' && old && old.updatedAt > updatedAt) return changes
  // "Opened" and "finished" are both kept.
  const all = what.kind === 'state' ? { ...old, ...body } : body
  return { ...changes, [path]: { ...what, body: { ...all, updatedAt }, tries: 0, retryAt: 0 } }
}

/** What the server would have answered. */
export function answerTo({ book, kind, id, body }: Change, state?: Json): Json {
  const { updatedAt, ...value } = body
  if (kind === 'progress') return { ...value, progressUpdatedAt: updatedAt }
  if (kind === 'state') return stateAfter(state ?? { totalProgression: 0 }, { state: { book, kind, id, body, tries: 0, retryAt: 0 } })
  return { bookId: book, id, updatedAt, value: { deleted: false, ...value } }
}

function stateAfter(state: Json, { progress, state: change }: { progress?: Change; state?: Change }): Json {
  const next = { ...state }
  if (progress) Object.assign(next, { locator: progress.body.locator, totalProgression: progress.body.totalProgression })
  if (change?.body.status !== undefined) next.status = change.body.status
  if (change?.body.opened) next.lastOpenedAt = Math.floor(change.body.updatedAt / 1000)
  return next
}

/** A saved answer to a GET, with the changes made since. */
export function withChanges(path: string, saved: unknown, changes: Changes): unknown {
  const m = /^\/api\/books\/([\w-]+)(?:\/(progress|highlights|marks))?$/.exec(path)
  if (!m) return saved
  const base = `/api/books/${m[1]}`
  const progress = changes[`${base}/progress`]
  if (m[2] === 'progress') {
    const at = (saved as { progressUpdatedAt?: number }).progressUpdatedAt ?? 0
    return progress && progress.body.updatedAt >= at ? answerTo(progress) : saved
  }
  if (m[2]) {
    const items = new Map((saved as { id: string; updatedAt: number }[]).map((item) => [item.id, item]))
    for (const change of Object.values(changes)) {
      if (change.book !== m[1] || change.kind !== m[2]) continue
      if ((items.get(change.id)?.updatedAt ?? 0) <= change.body.updatedAt) {
        items.set(change.id, answerTo(change) as { id: string; updatedAt: number })
      }
    }
    return [...items.values()]
  }
  const detail = saved as { state: Json }
  return { ...detail, state: stateAfter(detail.state, { progress, state: changes[`${base}/state`] }) }
}

/** What becomes of a change the server answered with this status, by the app's rules. */
export function afterSending(change: Change, status: number, now: number): 'sent' | 'stop' | Change {
  if (status >= 200 && status < 300) return 'sent'
  // The book may come back, and the clock may be put right: try again later, and less often.
  if (status === 400 || status === 403 || status === 404) {
    return { ...change, tries: change.tries + 1, retryAt: now + Math.min(60_000 * 2 ** change.tries, 86_400_000) }
  }
  return 'stop'
}

/** The files of a publication, from its manifest, as addresses. */
export function publicationFiles(manifest: { links?: { href?: string }[]; readingOrder?: { href?: string }[]; resources?: { href?: string }[] }, at: string) {
  const root = new URL('.', at)
  const files = new Set<string>()
  for (const { href } of [...manifest.links ?? [], ...manifest.readingOrder ?? [], ...manifest.resources ?? []]) {
    if (!href) continue
    const url = new URL(href, at)
    url.hash = ''
    if (url.origin === root.origin && url.pathname.startsWith(root.pathname) && url.href !== at) files.add(url.href)
  }
  return [...files]
}
