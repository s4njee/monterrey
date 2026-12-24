import { useMemo, useRef, useState, type FormEvent } from 'react'
import { api, type BookDetail } from '../api'
import { libraryChanged } from '../platform'
import { ReaderDialog } from '../reader/ReaderDialog'
import { FileDetails } from './FileDetails'
import { SaveCopies } from './SaveCopies'
import styles from '../pages/pages.module.css'

function dataUrl(file: File) {
  return new Promise<string>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result).split(',')[1] ?? '')
    reader.onerror = () => reject(new Error('Could not read the cover image.'))
    reader.readAsDataURL(file)
  })
}

export function LocalBookActions({ book, onChange, onHidden }: {
  book: BookDetail; onChange: () => void; onHidden: () => void
}) {
  const [panel, setPanel] = useState<'metadata' | 'file' | 'hide' | 'copy'>()
  const one = useMemo(() => [book.id], [book.id])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [title, setTitle] = useState(book.title)
  const [authors, setAuthors] = useState(book.authors.join('\n'))
  const [series, setSeries] = useState(book.series ?? '')
  const [index, setIndex] = useState(book.seriesIndex?.toString() ?? '')
  const [tags, setTags] = useState(book.tags?.join(', ') ?? '')
  const [defaultCover, setDefaultCover] = useState(false)
  const cover = useRef<HTMLInputElement>(null)
  const source = `/api/local/books/${encodeURIComponent(book.id)}`

  async function run(action: () => Promise<unknown>, after?: () => void) {
    setBusy(true)
    setError('')
    try { await action(); after?.() }
    catch (e) { setError((e as Error).message) }
    finally { setBusy(false) }
  }

  function submit(event: FormEvent) {
    event.preventDefault()
    void run(async () => {
      const file = defaultCover ? undefined : cover.current?.files?.[0]
      if (file && file.size > 12 << 20) throw new Error('Choose a cover image under 12 MB.')
      await api('PUT', `${source}/metadata`, {
        metadata: { title, authors: authors.split('\n'), series, seriesIndex: index === '' ? null : Number(index), tags: tags.split(',') },
        cover: file ? await dataUrl(file) : undefined, defaultCover,
      })
    }, saved)
  }

  function saved() {
    setPanel(undefined)
    libraryChanged()
    onChange()
  }

  return <>
    <button type="button" disabled={busy} onClick={() => {
      setTitle(book.title); setAuthors(book.authors.join('\n')); setSeries(book.series ?? '')
      setIndex(book.seriesIndex?.toString() ?? ''); setTags(book.tags?.join(', ') ?? '')
      setDefaultCover(false); setPanel('metadata'); setError('')
    }}>Edit metadata…</button>
    <button type="button" disabled={busy} onClick={() => { setError(''); setPanel('file') }}>Details in the file…</button>
    <button type="button" disabled={busy} onClick={() => {
      void run(() => api('POST', '/api/local/library/reveal', { id: book.id }))
    }}>Reveal in file manager</button>
    <button type="button" disabled={busy} onClick={() => { setError(''); setPanel('copy') }}>Save a copy…</button>
    <button type="button" disabled={busy} onClick={() => { setError(''); setPanel('hide') }}>Hide from library…</button>
    {panel === 'file' && <FileDetails book={book} close={() => setPanel(undefined)} changed={() => { libraryChanged(); onChange() }} />}
    {panel === 'copy' && <SaveCopies books={one} close={() => setPanel(undefined)} />}
    {error && !panel && <p role="alert">{error}</p>}
    {panel === 'metadata' && <ReaderDialog title="Edit metadata" close={() => { if (!busy) setPanel(undefined) }} initialFocus="input">
      <p>Edits apply in Monterrey only. Your original book will not change, unless you write them into it with Details in the file.</p>
      <form className={styles.catalogForm} onSubmit={submit}>
        <label>Title<input required maxLength={240} value={title} onChange={(e) => setTitle(e.target.value)} /></label>
        <label>Authors, one per line<textarea rows={3} value={authors} onChange={(e) => setAuthors(e.target.value)} /></label>
        <label>Series<input maxLength={160} value={series} onChange={(e) => setSeries(e.target.value)} /></label>
        <label>Series number<input type="number" step="any" value={index} onChange={(e) => setIndex(e.target.value)} /></label>
        <label>Tags, separated by commas<input value={tags} onChange={(e) => setTags(e.target.value)} /></label>
        <label>New cover<input type="file" ref={cover} accept="image/jpeg,image/png,image/webp,image/bmp" disabled={defaultCover} /></label>
        <label><input type="checkbox" checked={defaultCover} onChange={(e) => setDefaultCover(e.target.checked)} /> Use the original cover</label>
        {error && <p role="alert">{error}</p>}
        <div className={styles.detailButtons}>
          <button type="submit" disabled={busy} className={styles.primaryButton}>Save metadata</button>
          {book.metadataEdited && <button type="button" disabled={busy} className={styles.secondaryButton}
            onClick={() => { void run(() => api('DELETE', `${source}/metadata`), saved) }}>Reset all edits</button>}
        </div>
      </form>
    </ReaderDialog>}
    {panel === 'hide' && <ReaderDialog title="Hide book from library" close={() => { if (!busy) setPanel(undefined) }}>
      <p>Hide “{book.title}” and keep its reading history. The original at <strong>{book.file.path ?? book.file.name}</strong> will not be deleted. Open the file again to show it.</p>
      {error && <p role="alert">{error}</p>}
      <button type="button" disabled={busy} className={styles.primaryButton}
        onClick={() => { void run(() => api('POST', `${source}/hide`), () => { libraryChanged(); onHidden() }) }}>Hide book</button>
    </ReaderDialog>}
  </>
}

export function LibraryBackup() {
  const [panel, setPanel] = useState(false)
  const [busy, setBusy] = useState(false)
  return <>
    <button type="button" className={styles.secondaryButton} onClick={() => setPanel(true)}>Back up library…</button>
    {panel && <ReaderDialog title="Library backup" close={() => { if (!busy) setPanel(false) }}>
      <LibraryBackupControls onBusyChange={setBusy} />
    </ReaderDialog>}
  </>
}

export function LibraryBackupControls({ onBusyChange }: { onBusyChange?: (busy: boolean) => void }) {
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  async function backup(restore: boolean) {
    setBusy(true)
    onBusyChange?.(true)
    setMessage('')
    setError('')
    try {
      const result = await api<{ completed: boolean; summary?: { books: number; readingRecords: number; covers: number } }>(
        'POST', `/api/local/library/${restore ? 'restore' : 'backup'}`)
      if (result.completed && result.summary) {
        libraryChanged()
        setMessage(`Imported ${result.summary.books} book records, ${result.summary.readingRecords} reading records and ${result.summary.covers} covers.`)
      } else if (result.completed) setMessage('Library backup saved.')
    } catch (e) { setError((e as Error).message) }
    finally {
      setBusy(false)
      onBusyChange?.(false)
    }
  }
  return <>
    <p>Save book references, reading history, metadata edits and covers in one ZIP. It does not contain the original books or server credentials. Import keeps whichever changes are newer.</p>
    <div className={styles.detailButtons}>
      <button data-setting="backup" className={styles.primaryButton} type="button" disabled={busy} onClick={() => { void backup(false) }}>Export backup…</button>
      <button data-setting="restore" className={styles.secondaryButton} type="button" disabled={busy} onClick={() => { void backup(true) }}>Import backup…</button>
    </div>
    {busy && <p role="status">Working on library backup…</p>}
    {message && <p role="status">{message}</p>}
    {error && <p role="alert">{error}</p>}
  </>
}
