import { useEffect, useState } from 'react'
import { api, type ReadingLocator } from '../api'
import styles from './reader.module.css'

export type ReaderBookmarks = {
  bookId: string
  current?: ReadingLocator
  jump: (locator: ReadingLocator) => boolean | Promise<boolean>
}

type Bookmark = { id: string; locator: ReadingLocator; createdAt: number }
const revisionKey = 'monterrey.bookmarks-revision'

function labelFor({ title, locations }: ReadingLocator) {
  const position = locations?.position
  if (position) return title ? `${title} · Page ${position}` : `Page ${position}`
  return title || 'Saved position'
}

export function Bookmarks({ bookId, current, jump, afterJump }: ReaderBookmarks & { afterJump?: () => void }) {
  const path = `/api/local/books/${encodeURIComponent(bookId)}/bookmarks`
  const [items, setItems] = useState<Bookmark[]>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState('')
  const [retry, setRetry] = useState(0)

  useEffect(() => {
    const controller = new AbortController()
    const refresh = (event: StorageEvent) => {
      if (event.key === revisionKey && event.newValue?.startsWith(path + ':')) setRetry((attempt) => attempt + 1)
    }
    window.addEventListener('storage', refresh)
    api<Bookmark[]>('GET', path, undefined, { signal: controller.signal }).then((marks) => {
      if (!controller.signal.aborted) setItems(marks)
    }).catch((error: unknown) => {
      if (!controller.signal.aborted) setError(error instanceof Error ? error.message : 'Could not load bookmarks.')
    })
    return () => { controller.abort(); window.removeEventListener('storage', refresh) }
  }, [path, retry])

  async function act(action: () => Promise<void>) {
    setError('')
    setNotice('')
    setBusy(true)
    try { await action() } catch (error) { setError(error instanceof Error ? error.message : 'Could not update bookmarks.') }
    finally { setBusy(false) }
  }

  function announce() {
    try { localStorage.setItem(revisionKey, `${path}:${Date.now()}`) } catch { /* this window has its own result */ }
    setRetry((attempt) => attempt + 1)
  }

  return <section className={styles.bookmarkPane} aria-label="Saved bookmarks">
    <p className="t-caption">Saved on this computer. Bookmarks don’t sync with the server yet.</p>
    <div className={styles.bookmarkActions}>
      <button type="button" className={styles.control} disabled={busy || !items || !current} onClick={() => {
        if (!current) return
        void act(async () => {
          const item = await api<Bookmark>('POST', path, { locator: current })
          setItems((previous) => [item, ...(previous?.filter((other) => other.id !== item.id) ?? [])]
            .sort((a, b) => b.createdAt - a.createdAt))
          setNotice(`Bookmark saved for ${labelFor(item.locator)}.`)
          announce()
        })
      }}>Add bookmark</button>
      {error && !items && <button type="button" className={styles.control} onClick={() => {
        setError('')
        setRetry((attempt) => attempt + 1)
      }}>Retry</button>}
    </div>
    {!items && !error && <p role="status">Loading bookmarks…</p>}
    {items?.length === 0 && <p role="status">No bookmarks yet.</p>}
    {notice && <p role="status">{notice}</p>}
    {error && <p role="alert">{error}</p>}
    {Boolean(items?.length) && <ul className={styles.bookmarkList}>
      {items?.map((item) => <li key={item.id}>
        <button type="button" className={styles.control} title="Go to bookmark" disabled={busy} onClick={() => { void act(async () => {
          if (await jump(item.locator)) afterJump?.()
          else setError('Could not open this saved position.')
        }) }}>{labelFor(item.locator)}</button>
        <button type="button" className={styles.control} disabled={busy} aria-label={`Remove bookmark: ${labelFor(item.locator)}`}
          onClick={() => { void act(async () => {
            await api('DELETE', `${path}/${encodeURIComponent(item.id)}`)
            setItems((previous) => previous?.filter((other) => other.id !== item.id))
            setNotice('Bookmark removed.')
            announce()
          }) }}>Remove</button>
      </li>)}
    </ul>}
  </section>
}
