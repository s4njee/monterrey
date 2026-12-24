import { useEffect, useState } from 'react'
import { api, type BookDetail } from '../api'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'

type Status = { changes: string[]; why: string | null; original: boolean }

/** Writes edited details into the book's own file, or puts the original back (B17.7). */
export function FileDetails({ book, close, changed }: { book: BookDetail; close: () => void; changed: () => void }) {
  const path = `/api/local/books/${encodeURIComponent(book.id)}/file`
  const [status, setStatus] = useState<Status>()
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  useEffect(() => {
    const request = new AbortController()
    api<Status>('GET', path, undefined, { signal: request.signal }).then(setStatus)
      .catch((e: Error) => { if (!request.signal.aborted) setError(e.message) })
    return () => request.abort()
  }, [path])

  async function run(method: 'POST' | 'DELETE', done: string) {
    setBusy(true)
    setError('')
    setMessage('')
    try {
      setStatus(await api<Status>(method, path))
      setMessage(done)
      changed()
    } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }

  return <ReaderDialog title="Details in the file" close={() => { if (!busy) close() }}>
    <p>Edits you make in Monterrey stay in Monterrey. You can also write them into the file, so other apps and devices see them.</p>
    <p><strong>{book.file.path ?? book.file.name}</strong></p>
    {status?.why ? <p>{status.why}</p>
      : status && (status.changes.length
        ? <p>The file doesn’t have your edited {new Intl.ListFormat('en').format(status.changes)} yet. The new file is checked before it replaces yours, the original is kept,
          and your place, highlights and notes stay. A cover you chose isn’t written.</p>
        : <p>The file has the same details as Monterrey.</p>)}
    {busy && <p role="status">Working on the file…</p>}
    {message && <p role="status">{message}</p>}
    {error && <p role="alert">{error}</p>}
    <div className={styles.detailButtons}>
      {status && !status.why && status.changes.length > 0 && <button type="button" className={styles.primaryButton} disabled={busy}
        onClick={() => { void run('POST', 'The details are in the file.') }}>Write into the file</button>}
      {status?.original && <button type="button" className={styles.secondaryButton} disabled={busy}
        onClick={() => { void run('DELETE', 'The original file is back. Your edits stay in Monterrey.') }}>Put the original back</button>}
    </div>
  </ReaderDialog>
}
