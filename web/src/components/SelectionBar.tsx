import { useMemo, useState } from 'react'
import { api, bookPath, type BookSummary, type ShelfStatus } from '../api'
import { desktop, downloadBooks } from '../platform'
import { parts } from '../desktopParts'
import { eachOf } from '../personal'
import { useMay } from '../access'
import { AddTo } from './AddTo'
import { EditDetails } from './EditDetails'
import { PrivateBookAction } from './PrivateShelves'
import extra from '../pages/library.module.css'

const marks: [ShelfStatus | '', string][] = [['finished', 'Finished'], ['reading', 'Reading'], ['want', 'Want to read'], ['stopped', 'Stopped reading'], ['', 'Not started']]

/** What can be done with the books chosen on a shelf (B10.7). */
export function SelectionBar({ books, shown, collection, choose, changed, close }: {
  books: BookSummary[]
  /** Every book on the shelf now, for Select all. */
  shown: BookSummary[]
  collection?: string
  choose: (books: BookSummary[]) => void
  changed: (message: string) => void
  close: () => void
}) {
  const [adding, setAdding] = useState<'collection' | 'list'>()
  const [editing, setEditing] = useState(false)
  const [copying, setCopying] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const may = useMay()
  const ids = useMemo(() => books.map((b) => b.id), [books])
  const none = busy || !ids.length
  const what = `${ids.length} ${ids.length === 1 ? 'book' : 'books'}`
  async function run(work: () => Promise<unknown>, message?: string) {
    setBusy(true)
    setError('')
    try { const said = await work(); changed(message ?? String(said)) } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const button = (label: string, act: () => void) => <button type="button" className={extra.small} disabled={none} onClick={act}>{label}</button>
  return <div className={extra.selectionBar} role="region" aria-label="Chosen books">
    <strong role="status">{busy ? 'Working…' : ids.length ? `${what} chosen` : 'Choose books'}</strong>
    <button type="button" className={extra.small} disabled={busy} onClick={() => choose(ids.length < shown.length ? shown : [])}>
      {ids.length < shown.length ? 'Choose all shown' : 'Choose none'}</button>
    <select className={extra.small} aria-label="Mark as" disabled={none} value="mark" onChange={(e) => {
      const [status, label] = marks[Number(e.target.value)]
      void run(() => eachOf(ids, (id) => api('PUT', `${bookPath(id)}/state`, { status })), `${what} marked as ${label.toLowerCase()}.`)
    }}>
      <option value="mark" disabled>Mark as…</option>
      {marks.map(([status, label], i) => <option key={status} value={i}>{label}</option>)}
    </select>
    {button('Add to collection…', () => setAdding('collection'))}
    {button('Add to reading list…', () => setAdding('list'))}
    {collection && button('Remove from collection', () => {
      void run(() => eachOf(ids, (id) => api('PUT', `${bookPath(id)}/collection`, { name: collection, deleted: true, updatedAt: Date.now() })), `${what} removed from ${collection}.`)
    })}
    {may.download && button('Download', () => {
      if (desktop) void run(() => downloadBooks(ids))
      else location.assign(`/api/books/zip?${new URLSearchParams(ids.map((id) => ['book', id]))}`)
    })}
    {desktop && button('Save copies…', () => setCopying(true))}
    {may.edit && button('Edit details…', () => setEditing(true))}
    {may.admin && button('Hide', () => {
      if (confirm(`Hide ${what} from everyone's library? The files stay, and you can show them again in Admin.`)) {
        void run(() => api('POST', '/api/admin/books/hide', { books: ids, hidden: true }), `${what} hidden.`)
      }
    })}
    <PrivateBookAction books={ids} className={extra.small} disabled={none} done={changed} />
    <button type="button" className={extra.small} onClick={close}>Done</button>
    {error && <p role="alert">{error}</p>}
    {adding && <AddTo kind={adding} books={ids} close={() => setAdding(undefined)} done={(message) => { setAdding(undefined); changed(message) }} />}
    {copying && <parts.SaveCopies books={ids} close={() => setCopying(false)} />}
    {editing && <EditDetails books={ids} close={() => setEditing(false)} saved={(message) => { setEditing(false); changed(message) }} />}
  </div>
}
