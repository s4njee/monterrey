import { useState } from 'react'
import { mayDo } from '../access'
import type { BookDetail, User } from '../api'
import { canKeep, keepBook, removeKept, stopKeeping, useKeeping, useKept } from '../offline/kept'
import styles from '../pages/pages.module.css'

/** Keeps a book in this browser, to read without the server (B12.1). */
export function KeepForOffline({ book, user }: { book: BookDetail; user: User }) {
  const copy = useKept().find((b) => b.id === book.id)
  const done = useKeeping(book.id)
  const [error, setError] = useState('')
  // A reader who may only read online keeps no copies (B14.2).
  if (!canKeep || book.readingUnavailable || (!copy && !mayDo(user).download)) return null

  async function run(act: () => Promise<void>) {
    setError('')
    try { await act() } catch (e) {
      if ((e as Error).name !== 'AbortError') setError((e as Error).message)
    }
  }
  if (done !== undefined) return <>
    <button type="button" className={styles.secondaryButton} onClick={() => stopKeeping(book.id)}>Stop</button>
    <span className="t-caption" role="status">Keeping for offline, {Math.round(done * 100)}%. Leave this page open.</span>
  </>
  return <>
    {copy && !copy.partial
      ? <button type="button" className={styles.secondaryButton} onClick={() => { void run(() => removeKept(book.id)) }}>Remove offline copy</button>
      : <button type="button" className={styles.secondaryButton} onClick={() => { void run(() => keepBook(book.id, user)) }}>
        {copy ? 'Finish keeping for offline' : 'Keep for offline'}</button>}
    {error && <span className={styles.errorText} role="alert">{error}</span>}
  </>
}
