import { useEffect, useRef, useState } from 'react'
import { uploadBook } from '../uploadParts'
import { api, type BookDetail, type SeriesDetail } from '../api'
import { adminBook, type AdminBook, type Source } from '../details'
import { useMay } from '../access'
import { ReaderDialog } from '../reader/ReaderDialog'
import { EditDetails, EditSeries } from './EditDetails'
import { SourceMatch } from './SourceMatch'
import { BOOK_FILES } from '../pages/uploadFormat'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

function useSources() {
  const [sources, setSources] = useState<Source[]>([])
  useEffect(() => {
    api<Source[]>('GET', '/api/admin/sources').then((all) => setSources(all.filter((s) => s.enabled))).catch(() => {})
  }, [])
  return sources
}

/** Editing a book and looking it up, for whoever may; and hiding it, replacing its file or deleting it, for admins (B10.4, B10.10, B10.12, B14.2). */
export function AdminBookActions({ book, changed, gone }: { book: BookDetail; changed: (message: string) => void; gone: () => void }) {
  const [panel, setPanel] = useState<'edit' | 'match' | 'delete' | 'replace'>()
  const [details, setDetails] = useState<AdminBook>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [sent, setSent] = useState(0)
  const sources = useSources()
  const { admin } = useMay()
  const file = useRef<HTMLInputElement>(null)
  useEffect(() => { if (admin) api<AdminBook>('GET', adminBook(book.id)).then(setDetails).catch(() => {}) }, [admin, book.id])
  async function run(work: () => Promise<unknown>, done: () => void) {
    setBusy(true)
    setError('')
    try { await work(); setPanel(undefined); done() } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const close = () => { if (!busy) { setPanel(undefined); setError('') } }
  const saved = (message: string) => { setPanel(undefined); changed(message) }
  return <>
    <button type="button" onClick={() => setPanel('edit')}>Edit details…</button>
    {sources.length > 0 && <button type="button" onClick={() => setPanel('match')}>Look up details online…</button>}
    {admin && <button type="button" disabled={busy} onClick={() => {
      if (confirm(`Hide “${book.title}” from everyone's library? Its file stays, and you can show it again in Admin.`)) {
        void run(() => api('POST', '/api/admin/books/hide', { books: [book.id], hidden: true }), gone)
      }
    }}>Hide from the library</button>}
    {details?.uploaded && <>
      <button type="button" onClick={() => setPanel('replace')}>Replace the file…</button>
      <button type="button" onClick={() => setPanel('delete')}>Delete…</button>
    </>}
    {error && !panel && <p role="alert">{error}</p>}
    {panel === 'edit' && <EditDetails books={[book.id]} close={close} saved={saved} />}
    {panel === 'match' && <SourceMatch target={{ book: book.id, title: book.title, author: book.authors[0] }} sources={sources} close={close} saved={saved} />}
    {panel === 'delete' && <ReaderDialog title={`Delete “${book.title}”?`} close={close}>
      <p>Its file, <strong>{book.file.source ?? book.file.name}</strong>, is deleted from the server, along with everyone’s place, highlights and notes in it. This can’t be undone.</p>
      {error && <p role="alert">{error}</p>}
      <div className={extra.actions}>
        <button type="button" className={styles.primaryButton} disabled={busy} onClick={() => { void run(() => api('DELETE', adminBook(book.id)), gone) }}>
          {busy ? 'Deleting…' : 'Delete the book'}</button>
        <button type="button" className={styles.secondaryButton} disabled={busy} onClick={close}>Keep it</button>
      </div>
    </ReaderDialog>}
    {panel === 'replace' && <ReaderDialog title="Replace the file" close={close}>
      <p>The new file takes the place of <strong>{book.file.source ?? book.file.name}</strong>. Everyone keeps their place, highlights and notes, so use another copy of the same book.</p>
      <form className={extra.form} onSubmit={(event) => {
        event.preventDefault()
        const chosen = file.current?.files?.[0]
        if (chosen) void run(async () => {
          await uploadBook(chosen, (bytes) => setSent(bytes / chosen.size), { replaces: book.id })
        }, () => changed('The file was replaced.'))
      }}>
        <label>New file<input ref={file} required type="file" accept={BOOK_FILES} disabled={busy} /></label>
        {busy && <progress value={sent} max={1} aria-label="Sending the file" />}
        {error && <p role="alert">{error}</p>}
        <div><button type="submit" className={styles.primaryButton} disabled={busy}>{busy ? 'Replacing…' : 'Replace it'}</button></div>
      </form>
    </ReaderDialog>}
  </>
}

export function AdminSeriesActions({ series, changed }: { series: SeriesDetail; changed: (message: string, id?: string) => void }) {
  const [panel, setPanel] = useState<'series' | 'books' | 'match'>()
  const sources = useSources()
  const close = () => setPanel(undefined)
  const saved = (message: string) => { close(); changed(message) }
  return <>
    <button type="button" className={styles.secondaryButton} onClick={() => setPanel('series')}>Edit series…</button>
    <button type="button" className={styles.secondaryButton} onClick={() => setPanel('books')}>Edit its books…</button>
    {sources.length > 0 && <button type="button" className={styles.secondaryButton} onClick={() => setPanel('match')}>Look up…</button>}
    {panel === 'series' && <EditSeries series={series} close={close} saved={(s) => { close(); changed('Series saved.', s.id) }} />}
    {panel === 'books' && <EditDetails books={series.items.map((b) => b.id)} series={series} close={close} saved={saved} />}
    {panel === 'match' && <SourceMatch target={{ series }} sources={sources} close={close} saved={saved} />}
  </>
}
