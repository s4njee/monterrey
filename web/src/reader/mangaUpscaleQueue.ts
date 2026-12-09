export type UpscalePage =
  | { state: 'processing' }
  | { state: 'ready'; url: string }
  | { state: 'error'; message: string }

type Work = {
  controller: AbortController
  background: boolean
  page: UpscalePage
}

export type UpscaleSnapshot = { bookId?: string; pages: ReadonlyMap<number, UpscalePage> }

/**
 * Keep at most the current and next page. Work follows the page rather than
 * the slot, so a page turn can immediately use (or finish) its prefetch.
 */
export class MangaUpscaleQueue {
  private bookId?: string
  private current = -1
  private next?: number
  private painted = false
  private jobs = new Map<number, Work>()
  private enhance: (id: string, page: number, signal: AbortSignal) => Promise<string>
  private releaseUrl: (url: string) => void
  private update: (snapshot: UpscaleSnapshot) => void

  constructor(
    enhance: (id: string, page: number, signal: AbortSignal) => Promise<string>,
    releaseUrl: (url: string) => void,
    update: (snapshot: UpscaleSnapshot) => void,
  ) {
    this.enhance = enhance
    this.releaseUrl = releaseUrl
    this.update = update
  }

  target(bookId: string | undefined, current: number, next?: number) {
    if (next === current) next = undefined
    const changedBook = this.bookId !== bookId
    const changedPage = changedBook || this.current !== current
    if (!changedPage && this.next === next) return
    this.bookId = bookId
    this.current = current
    this.next = next
    if (changedPage) this.painted = false
    const currentReady = !changedBook && this.jobs.get(current)?.page.state === 'ready'
    for (const [index, work] of this.jobs) {
      const keepCurrent = index === current && !(changedPage && work.background && work.page.state === 'error')
      // Never keep working ahead of a new unresolved current page.
      const keepNext = index === next && (currentReady || work.page.state === 'ready')
      if (changedBook || !bookId || !(keepCurrent || keepNext)) this.remove(index, work)
    }
    this.pump()
  }

  originalPainted(bookId: string, index: number) {
    if (this.bookId !== bookId || this.current !== index || this.painted) return
    this.painted = true
    this.pump()
  }

  retryCurrent() {
    const work = this.jobs.get(this.current)
    if (work?.page.state !== 'error') return
    this.remove(this.current, work)
    this.pump()
  }

  clear() {
    this.target(undefined, -1)
  }

  private remove(index: number, work: Work) {
    this.jobs.delete(index)
    if (work.page.state === 'processing') work.controller.abort()
    else if (work.page.state === 'ready') this.releaseUrl(work.page.url)
  }

  private publish() {
    this.update({ bookId: this.bookId, pages: new Map(Array.from(this.jobs, ([index, work]) => [index, work.page])) })
  }

  private pump() {
    const current = this.jobs.get(this.current)?.page
    if (this.bookId) {
      if (!current && this.painted) this.start(this.bookId, this.current, false)
      else if (current?.state === 'ready' && this.next !== undefined && !this.jobs.has(this.next))
        this.start(this.bookId, this.next, true)
    }
    this.publish()
  }

  private start(bookId: string, index: number, background: boolean) {
    const controller = new AbortController()
    const work: Work = { controller, background, page: { state: 'processing' } }
    this.jobs.set(index, work)
    void this.enhance(bookId, index, controller.signal).then(url => {
      if (this.jobs.get(index) !== work) { this.releaseUrl(url); return }
      work.page = { state: 'ready', url }
      this.pump()
    }).catch(error => {
      if (this.jobs.get(index) !== work) return
      if (work.background && this.current === index) {
        // A speculative failure may just mean the archive was still busy.
        // Once the original arrives, give it the usual foreground attempt.
        this.remove(index, work)
        this.pump()
        return
      }
      work.page = { state: 'error', message: error instanceof Error ? error.message : 'Could not upscale this page.' }
      this.publish()
    })
  }
}
