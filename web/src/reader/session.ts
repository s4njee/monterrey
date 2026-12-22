// Time spent reading, for the reader's own statistics (B10.9). The rules and their cases
// are shared with the app: design/reading-session.json.
import { api, bookPath } from '../api'

const idleSeconds = 300
const pageStep = 4
export const leastSeconds = 10

export type Sitting = { id: string; day: string; seconds: number; pages: number }

/** Adds up a sitting from page turns, told with the local day, the time in seconds and the page. */
export class SessionClock {
  readonly sittings: Sitting[] = []
  private last?: { at: number; page?: number }
  private readonly newId: () => string
  constructor(newId: () => string) { this.newId = newId }

  /** A page is shown. Without one, time only passes. */
  turn(day: string, at: number, page?: number) {
    const last = this.last
    this.last = { at, page: page ?? last?.page }
    let sitting = this.sittings.at(-1)
    if (sitting?.day !== day) this.sittings.push(sitting = { id: this.newId(), day, seconds: 0, pages: 0 })
    if (!last) return
    sitting.seconds += Math.min(Math.max(0, at - last.at), idleSeconds)
    const read = page !== undefined && last.page !== undefined ? page - last.page : 0
    if (read > 0 && read <= pageStep) sitting.pages += read
  }

  /** Reading stops until the next turn: the time away doesn't count. */
  pause(day: string, at: number) {
    if (!this.last) return
    this.turn(day, at)
    this.last = undefined
  }
}

export function localDay(now = new Date()) {
  const two = (n: number) => String(n).padStart(2, '0')
  return `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())}`
}

type Waiting = Record<string, { book: string; day: string; seconds: number; pages: number }>

/** Keeps a book's sittings and sends them. What isn't sent waits in this browser. */
export class ReadingSession {
  private readonly clock = new SessionClock(() => crypto.randomUUID?.().replaceAll('-', '') ?? `${Date.now().toString(36)}${Math.random().toString(36).slice(2)}`)
  private readonly key: string
  private readonly book: string
  private page?: number
  private sent = 0
  private away = false

  constructor(user: number, book: string) {
    this.key = `monterrey.sessions.${user}`
    this.book = book
  }

  turn(page?: number) {
    this.page = page
    if (this.away || document.hidden) return
    this.clock.turn(localDay(), Date.now() / 1000, page)
    if (Date.now() - this.sent > 60_000) this.send()
  }

  back = () => {
    if (!this.away) return
    this.away = false
    this.turn(this.page)
  }

  leave = () => {
    if (this.away) return
    this.away = true
    this.clock.pause(localDay(), Date.now() / 1000)
    this.send()
  }

  private waiting(): Waiting {
    try { return JSON.parse(localStorage.getItem(this.key) ?? '{}') as Waiting } catch { return {} }
  }

  private keep(change: (waiting: Waiting) => void) {
    const waiting = this.waiting()
    change(waiting)
    try {
      if (Object.keys(waiting).length) localStorage.setItem(this.key, JSON.stringify(waiting))
      else localStorage.removeItem(this.key)
    } catch { /* storage may be blocked */ }
    return waiting
  }

  private send() {
    this.sent = Date.now()
    const waiting = this.keep((all) => {
      for (const { id, day, seconds, pages } of this.clock.sittings) {
        if (seconds >= leastSeconds) all[id] = { book: this.book, day, seconds: Math.round(seconds), pages }
      }
    })
    // Sittings of past days are sent once.
    this.clock.sittings.splice(0, this.clock.sittings.length - 1)
    for (const [id, { book, ...sitting }] of Object.entries(waiting)) {
      void api('PUT', `${bookPath(book)}/sessions/${id}`, sitting, { keepalive: true })
        .then(() => true, (e: { status?: number }) => e.status === 400 || e.status === 404)
        .then((done) => {
          if (done) this.keep((all) => { if (all[id]?.seconds === sitting.seconds) delete all[id] })
        })
    }
  }
}
