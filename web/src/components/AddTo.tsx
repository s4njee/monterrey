import { useEffect, useId, useState } from 'react'
import { api, bookPath, type CollectionSummary } from '../api'
import { addToList, bookEntry, eachOf, readingLists, type ListDetail, type ListSummary } from '../personal'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

const count = (n: number) => `${n} ${n === 1 ? 'book' : 'books'}`

/** Adds books to a collection (B10.7) or a reading list (B10.6), new or there already. */
export function AddTo({ kind, books, close, done }: {
  kind: 'collection' | 'list'; books: string[]; close: () => void; done: (message: string) => void
}) {
  const [collections, setCollections] = useState<CollectionSummary[]>([])
  const [lists, setLists] = useState<ListSummary[]>()
  const [name, setName] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const id = useId()
  useEffect(() => {
    const controller = new AbortController()
    if (kind === 'list') readingLists(controller.signal).then((all) => setLists(all.filter((l) => l.mine))).catch((e: Error) => setError(e.message))
    else api<CollectionSummary[]>('GET', '/api/collections', undefined, { signal: controller.signal }).then(setCollections).catch(() => {})
    return () => controller.abort()
  }, [kind])
  async function run(work: () => Promise<string>) {
    setBusy(true)
    setError('')
    try { done(await work()) } catch (e) { setError((e as Error).message); setBusy(false) }
  }
  const title = name.trim()
  return <ReaderDialog title={kind === 'list' ? 'Add to a reading list' : 'Add to a collection'} close={() => { if (!busy) close() }} initialFocus="input">
    {kind === 'list' && !!lists?.length && <ul className={extra.ordered}>{lists.map((l) => <li key={l.id}>
      <span className={extra.orderedName}>{l.name} <span className={extra.count}>{count(l.entries)}</span></span>
      <button type="button" className={extra.small} disabled={busy} aria-label={`Add to ${l.name}`} onClick={() => {
        void run(async () => {
          const added = await addToList(l.id, books)
          return added ? `${count(added)} added to ${l.name}.` : `${l.name} already has ${books.length === 1 ? 'it' : 'them'}.`
        })
      }}>Add</button>
    </li>)}</ul>}
    <form className={extra.form} onSubmit={(event) => {
      event.preventDefault()
      if (title) void run(async () => {
        if (kind === 'list') await api<ListDetail>('POST', '/api/lists', { name: title, entries: books.map(bookEntry) })
        else await eachOf(books, (book) => api('PUT', `${bookPath(book)}/collection`, { name: title, updatedAt: Date.now() }))
        return `${count(books.length)} added to ${title}.`
      })
    }}>
      <label>{kind === 'list' ? 'New reading list' : 'Collection'}
        <input value={name} maxLength={80} list={id} onChange={(e) => setName(e.target.value)} /></label>
      <datalist id={id}>{collections.map((c) => <option key={c.name} value={c.name} />)}</datalist>
      {error && <p role="alert">{error}</p>}
      <div><button type="submit" className={styles.primaryButton} disabled={busy || !title}>
        {busy ? 'Adding…' : kind === 'list' ? 'Make the list' : `Add ${count(books.length)}`}</button></div>
    </form>
  </ReaderDialog>
}
