import { useEffect, useId, useState } from 'react'
import { api, bookPath, openedIn, readerHref, type BookSummary } from '../api'
import styles from './reader.module.css'

export const finishPrompt = 'You reached the last page.'

export function resumePrompt(offer: { locator: { locations?: { position?: number } }; deviceName?: string }) {
  const page = offer.locator.locations?.position
  const device = offer.deviceName || 'another device'
  return page ? `Continue from page ${page} on ${device}?` : `Continue from ${device}?`
}

export function ResumeNotice({ offer, jump, stay }: {
  offer: { locator: { locations?: { position?: number } }; deviceName?: string }
  jump: () => void
  stay: () => void
}) {
  const prompt = useId()
  return <>
    <p id={prompt}>{resumePrompt(offer)}</p>
    <div className={styles.noticeActions}>
      <button type="button" className={styles.control} onClick={jump} aria-describedby={prompt}>Jump</button>
      <button type="button" className={styles.control} onClick={stay} aria-describedby={prompt}>Stay</button>
    </div>
  </>
}

/** `finish` resolves to whether the book was marked. */
export function FinishNotice({ bookId, finish, later, error }: {
  bookId: string; finish: () => Promise<boolean>; later: () => void; error?: string
}) {
  const prompt = useId()
  const [next, setNext] = useState<BookSummary | null>(null)
  const [opening, setOpening] = useState(false)
  // What follows in the order this book was opened from: its series or a decade (B10.2).
  useEffect(() => {
    const controller = new AbortController()
    const order = openedIn()
    api<{ next: BookSummary | null }>('GET', `${bookPath(bookId)}/next${order ? `?${order}` : ''}`, undefined, { signal: controller.signal })
      .then((result) => { if (!controller.signal.aborted) setNext(result.next) }).catch(() => {})
    return () => controller.abort()
  }, [bookId])
  async function open() {
    if (!next) return
    setOpening(true)
    if (!await finish()) return setOpening(false)
    history.pushState(null, '', readerHref(next.id, { order: openedIn() || undefined }))
    dispatchEvent(new PopStateEvent('popstate'))
  }
  return <>
    <p id={prompt}>{finishPrompt}</p>
    {error && <p role="alert">{error}</p>}
    <div className={styles.noticeActions}>
      {next && !next.readingUnavailable && <button type="button" className={styles.control} disabled={opening} data-primary=""
        onClick={() => { void open() }} aria-describedby={prompt}>Read next: {next.title}</button>}
      <button type="button" className={styles.control} disabled={opening} onClick={() => { void finish() }} aria-describedby={prompt}>Mark as finished</button>
      <button type="button" className={styles.control} onClick={later} aria-describedby={prompt}>Later</button>
    </div>
  </>
}
