import { useEffect, useState } from 'react'
import { readerHref } from '../api'
import { koreaderBook, placeText, sendKoreader, type KoreaderBook } from '../koreader'
import styles from '../pages/pages.module.css'

/**
 * Where KOReader was in this file, to open there if you choose to (B12.2). Nothing moves by
 * itself: an e-reader that was left behind would undo your progress.
 */
export function KoreaderPlace({ book, order }: { book: string; order: string }) {
  const [found, setFound] = useState<KoreaderBook>()
  const [said, setSaid] = useState('')
  const [busy, setBusy] = useState(false)
  useEffect(() => {
    const controller = new AbortController()
    // Without an answer (offline, an older server) there's nothing to offer.
    koreaderBook(book, controller.signal).then(setFound).catch(() => {})
    return () => controller.abort()
  }, [book])

  async function send() {
    setBusy(true)
    setSaid('')
    try {
      setFound(await sendKoreader(book))
      setSaid('Sent. On your e-reader, choose Pull progress from other devices.')
    } catch (e) {
      setSaid((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const place = found?.place
  if (!place && !found?.server) return null
  return <section className={styles.koreader} aria-label="KOReader">
    <p className={`t-body ${styles.secondary}`}>
      {place ? `KOReader: ${placeText(place)}` : `No place for this book on ${found!.server} yet.`}
    </p>
    {place && <a className={styles.linkButton} href={readerHref(book, { locator: place.locator, order })}>Use this place</a>}
    {found?.server && <button type="button" className={styles.linkButton} disabled={busy}
      onClick={() => { void send() }}>Send my place</button>}
    <p className="t-caption" role="status">{said}</p>
  </section>
}
