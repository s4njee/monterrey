import { api, bookPath, type ReadingLocator, type RemoteProgress } from '../api'

type Position = { locator: ReadingLocator; totalProgression: number; updatedAt: number }
type SavedPosition = Position & { pending: boolean }
type Offer = RemoteProgress & { locator: ReadingLocator }
export type Resume = { initial?: ReadingLocator; offer?: Offer }

function differentPages(local: Position, remote: Offer, pages: number) {
  const a = local.locator.locations?.position
  const b = remote.locator.locations?.position
  if (a && b) return Math.abs(a - b) > 1
  return Math.abs(local.totalProgression - remote.totalProgression) * Math.max(1, pages) > 1
}

export function chooseResume(local: Position | undefined, remote: RemoteProgress | undefined, pages: number): Resume {
  if (!remote?.locator) return { initial: local?.locator }
  if (!local) return { initial: remote.locator }
  if (remote.progressUpdatedAt <= local.updatedAt) return { initial: local.locator }
  const offer = { ...remote, locator: remote.locator }
  return differentPages(local, offer, pages)
    ? { initial: local.locator, offer }
    : { initial: remote.locator }
}

function identity(locator: ReadingLocator) {
  return JSON.stringify([locator.href, locator.locations?.position, locator.locations?.progression, locator.text?.highlight])
}

/** Throttles writes without losing the last page when the tab closes. */
export class BrowserProgress {
  private readonly storageKey: string
  private readonly path: string
  private stored?: SavedPosition
  private latest?: ReadingLocator
  private timer?: number
  private readonly inFlight = new Set<number>()
  private lastSent = 0
  private sending: Promise<void> = Promise.resolve()
  private clock = 0
  private ready = false
  private held = false
  private closed = false
  private recordInitial = false
  private initialized = false
  private failures = 0
  /** Told of every page shown, for statistics (B10.9). */
  turned?: (page?: number) => void

  private readonly restart: boolean

  /** `restart` is a book read again from its start: a new reading (B10.8). */
  constructor(userId: number, bookId: string, restart = false) {
    this.restart = restart
    this.path = bookPath(bookId)
    this.storageKey = `monterrey.progress.${userId}.${bookId}`
    try {
      const json = localStorage.getItem(this.storageKey)
      if (json) {
        const saved = JSON.parse(json) as SavedPosition
        if (saved.locator?.href && Number.isFinite(saved.updatedAt)) this.stored = saved
      }
    } catch {
      // Web storage may be unavailable. The server remains the source of progress.
    }
    this.clock = this.stored?.updatedAt ?? 0
  }

  async open(pages: number, explicit: boolean, signal: AbortSignal): Promise<Resume> {
    const remote = await api<RemoteProgress>('GET', `${this.path}/progress`, undefined, { signal })
    this.clock = Math.max(this.clock, remote.progressUpdatedAt ?? 0)
    this.recordInitial = explicit
    if (explicit) return {}
    const resume = chooseResume(this.stored, remote, pages)
    this.held = Boolean(resume.offer)
    if (!resume.offer && remote.locator && (this.stored?.updatedAt ?? 0) < remote.progressUpdatedAt) {
      this.save({ locator: remote.locator, updatedAt: remote.progressUpdatedAt,
        totalProgression: remote.totalProgression, pending: false })
    }
    return resume
  }

  opened() {
    if (this.ready || this.closed) return
    this.ready = true
    const state = (body: object) => api('PUT', `${this.path}/state`, body)
    void (this.restart ? state({ status: 'reading' }) : Promise.resolve())
      .then(() => state({ opened: true, status: 'reading' })).catch(() => {})
    this.schedule()
  }

  observe(locator: ReadingLocator) {
    if (this.closed) return
    const previous = this.latest
    this.latest = locator
    this.turned?.(locator.locations?.position)
    if (this.held) return
    if (!this.initialized) {
      this.initialized = true
      if (!this.recordInitial) return
    }
    if (previous && identity(previous) === identity(locator)) return
    this.enqueue(locator)
  }

  jumpTo(offer: Offer) {
    this.held = false
    this.initialized = true
    this.latest = offer.locator
    this.save({
      locator: offer.locator, totalProgression: offer.totalProgression,
      updatedAt: offer.progressUpdatedAt, pending: false,
    })
  }

  stay() {
    this.held = false
    this.initialized = true
    const here = this.latest ?? this.stored?.locator
    if (here) this.enqueue(here)
  }

  private enqueue(locator: ReadingLocator) {
    this.clock = Math.max(Date.now(), this.clock + 1)
    this.save({ locator, totalProgression: locator.locations?.totalProgression ?? 0, updatedAt: this.clock, pending: true })
    this.schedule()
  }

  private save(position: SavedPosition) {
    this.stored = position
    try {
      localStorage.setItem(this.storageKey, JSON.stringify(position))
    } catch {
      // Keep the current revision in memory until it can be sent.
    }
  }

  private schedule() {
    if (!this.ready || this.closed || this.held || !this.stored?.pending || this.timer !== undefined) return
    const retryDelay = this.failures ? Math.min(60_000, 2000 * 2 ** Math.min(this.failures - 1, 5)) : 0
    this.timer = window.setTimeout(this.flush, Math.max(200, this.lastSent + 10_000 - Date.now(), retryDelay))
  }

  flush = () => {
    window.clearTimeout(this.timer)
    this.timer = undefined
    const current = this.stored
    if (!this.ready || this.held || !current?.pending || this.inFlight.has(current.updatedAt)) return
    const { locator, totalProgression, updatedAt } = current
    this.lastSent = Date.now()
    this.inFlight.add(updatedAt)
    this.sending = api<RemoteProgress>('PUT', `${this.path}/progress`, { locator, totalProgression, updatedAt }, { keepalive: true })
      .then((winner) => {
        this.clock = Math.max(this.clock, winner.progressUpdatedAt)
        this.failures = 0
        // Reopening compares the local page against the winning server revision.
        if (this.stored?.updatedAt === updatedAt) this.save({ ...current, pending: false })
      })
      .catch(() => { this.failures += 1 })
      .finally(() => {
        this.inFlight.delete(updatedAt)
        this.schedule()
      })
  }

  /** Sends the place now, and waits until it has arrived or failed. */
  sent() {
    this.flush()
    return this.sending
  }

  close() {
    this.closed = true
    this.flush()
  }
}
