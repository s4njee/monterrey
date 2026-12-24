// Highlights and notes from every book (backlog B7.1): search, filters by book and colour,
// and an export of them all as Markdown. The rules are the app's too (design/notes.json).
import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { api, detailHref } from '../api'
import { writeNotesFolder } from '../notesFolder'
import { desktop, downloadFile, downloadText, notesFolder, pickNotesFolder, saveNotesCsv, saveNotesZip, stopNotesFolder } from '../platform'
import { markPlace } from '../reader/marks'
import { highlightColors, nameColors, useColorNames } from '../reader/colorNames'
import { filterNotes, noteHref, notesFiles, readwiseCsv, tagsIn, type NotesBook } from '../reader/notes'
import { setLooksBack, useLooksBack } from '../reader/lookBack'
import { radioKeys } from '../reader/radioKeys'
import { zipFiles } from '../zip'
import { NoteText } from '../components/NoteText'
import { ShareQuote } from '../components/ShareQuote'
import { Tags } from '../components/Tags'
import { NotesImport } from './NotesImport'
import { Link } from '../components/Link'
import styles from './notes.module.css'
import pages from './pages.module.css'

export function NotesPage({ actions, serverName }: { actions?: ReactNode; serverName?: string }) {
  const [books, setBooks] = useState<NotesBook[]>()
  const [query, setQuery] = useState('')
  const [book, setBook] = useState('')
  const [color, setColor] = useState<string>()
  const [tag, setTag] = useState('')
  const [naming, setNaming] = useState(false)
  const { names, given } = useColorNames()
  const [sharing, setSharing] = useState<{ quote: string; book: NotesBook }>()
  const looksBack = useLooksBack()
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [exporting, setExporting] = useState(false)
  const [importing, setImporting] = useState<File>()
  const [folder, setFolder] = useState<string | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    const load = () => {
      void api<{ books: NotesBook[] }>('GET', '/api/notes', undefined, { signal: controller.signal })
        .then((list) => { setBooks(list.books); setError('') })
        .catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    }
    const visible = () => { if (!document.hidden) load() }
    load()
    document.addEventListener('visibilitychange', visible)
    addEventListener('monterrey:library-changed', load)
    return () => {
      controller.abort()
      document.removeEventListener('visibilitychange', visible)
      removeEventListener('monterrey:library-changed', load)
    }
  }, [])

  const used = useMemo(() => new Set(books?.flatMap((b) => b.highlights.map((h) => h.value.color ?? 'paper'))), [books])
  // A choice whose last note has gone doesn't hide the rest.
  const chosenBook = books?.some((b) => b.id === book) ? book : ''
  const chosenColor = color && used.has(color) ? color : undefined
  const tags = useMemo(() => tagsIn(books ?? []), [books])
  const chosenTag = tags.includes(tag) ? tag : ''
  const shown = useMemo(() => filterNotes(books ?? [], { book: chosenBook, color: chosenColor, query, tag: chosenTag }),
    [books, chosenBook, chosenColor, query, chosenTag])
  const count = (b: NotesBook) => b.highlights.length + b.marks.length
  const about = (b: NotesBook) => [b.authors.join(', '), desktop && serverName && (b.synced ? `Syncs with ${serverName}` : 'Only on this computer')]
    .filter(Boolean).join(' · ')

  useEffect(() => { if (desktop) void notesFolder().then((is) => setFolder(is.folder)).catch(() => {}) }, [])

  async function act(work: () => Promise<string | false | void>) {
    setExporting(true)
    setMessage('')
    setError('')
    try {
      setMessage(await work() || '')
    } catch (e) { setError((e as Error).message) }
    finally { setExporting(false) }
  }
  const day = () => new Date().toLocaleDateString('sv')
  const exportAll = () => act(async () => {
    const zip = new Blob([zipFiles(notesFiles(books!, names))], { type: 'application/zip' })
    if (desktop) return (await saveNotesZip(zip)).saved && 'Notes saved.'
    downloadFile(`Cafe notes ${day()}.zip`, zip)
  })
  const exportCsv = () => act(async () => {
    const csv = readwiseCsv(books!)
    if (desktop) return (await saveNotesCsv(csv)).saved && 'Highlights saved. Import the file on Readwise’s website.'
    downloadText(`Cafe highlights ${day()}.csv`, csv, 'text/csv')
  })
  const keepInFolder = () => act(async () => {
    const { folder: picked } = await pickNotesFolder()
    setFolder(picked)
    if (picked && picked !== folder) {
      await writeNotesFolder()
      return 'A file for each book is in the folder now, and changes as your notes do.'
    }
  })
  const files = <div className={styles.files}>
    {!!books?.length && <>
      <button type="button" className={pages.secondaryButton} disabled={exporting} onClick={() => void exportAll()}>Export all</button>
      <button type="button" className={pages.secondaryButton} disabled={exporting} onClick={() => void exportCsv()}>Export for Readwise</button>
    </>}
    <label className={pages.secondaryButton}>Import…<input type="file" hidden accept=".txt,.json,.lua" onChange={(e) => {
      const file = e.target.files?.[0]
      e.target.value = ''
      setMessage('')
      if (file) setImporting(file)
    }} /></label>
    {desktop && <button type="button" className={pages.secondaryButton} disabled={exporting}
      onClick={() => void keepInFolder()}>{folder ? 'Change folder…' : 'Keep in a folder…'}</button>}
    {folder && <p className="t-caption">Kept in {folder}. <button type="button" className={pages.linkButton}
      onClick={() => void act(async () => { setFolder((await stopNotesFolder()).folder); return 'The files stay as they are now.' })}>Stop</button></p>}
  </div>

  return <>
    <header className={pages.header}>
      <h1 className="t-screen-title">Notes</h1>
      <nav className={pages.headerActions} aria-label="Account controls">{actions}</nav>
    </header>
    <div className={pages.rule} />
    {message && <p role="status" className="t-caption">{message}</p>}
    {error && <p role="alert" className={pages.error}>{error}</p>}
    {importing && <NotesImport key={importing.name + importing.lastModified} file={importing} close={() => setImporting(undefined)} added={(done) => {
      setImporting(undefined)
      setMessage(done)
      dispatchEvent(new Event('monterrey:library-changed'))
    }} />}
    {sharing && <ShareQuote {...sharing} close={() => setSharing(undefined)} />}
    {!books ? !error && <p role="status">Loading notes…</p>
      : !books.length ? <>
        <p className="t-body">Highlights and notes from every book show here. You can bring in those from a Kindle’s My Clippings.txt or from KOReader.</p>
        {files}
      </> : <>
        {files}
        <div className={styles.tools}>
          <input type="search" aria-label="Search quotes and notes" placeholder="Search quotes and notes" value={query}
            onChange={(e) => setQuery(e.target.value)} />
          <select aria-label="Book" value={chosenBook} onChange={(e) => setBook(e.target.value)}>
            <option value="">All books</option>
            {books.map((b) => <option key={b.id} value={b.id}>{b.title} · {count(b)}</option>)}
          </select>
          {!!tags.length && <select aria-label="Tag" value={chosenTag} onChange={(e) => setTag(e.target.value)}>
            <option value="">All tags</option>
            {tags.map((name) => <option key={name}>{name}</option>)}
          </select>}
          {!!used.size && !naming && <button type="button" className={pages.secondaryButton} onClick={() => setNaming(true)}>Name colours</button>}
        </div>
        {naming && <ColorNames given={given} close={() => setNaming(false)} />}
        {used.size > 1 && <div className={styles.colors} role="radiogroup" aria-label="Filter by colour" onKeyDown={radioKeys}>
          <button type="button" role="radio" aria-checked={!chosenColor} tabIndex={chosenColor ? -1 : 0} onClick={() => setColor(undefined)}>All colours</button>
          {Object.entries(names).filter(([id]) => used.has(id)).map(([id, name]) =>
            <button key={id} type="button" role="radio" aria-checked={chosenColor === id} tabIndex={chosenColor === id ? 0 : -1} data-tint={id}
              onClick={() => setColor(id)}>{name}</button>)}
        </div>}
        <label className={styles.lookBack}><input type="checkbox" checked={looksBack} onChange={(e) => setLooksBack(e.target.checked)} /> Show a few past highlights in the library each day</label>
        {!shown.length && <p role="status">No notes match.</p>}
        {shown.map(({ book: b, groups, pageNotes }) => <section key={b.id} className={styles.book} aria-label={b.title}>
          <h2 className="t-card-title"><Link href={detailHref(b.id)}>{b.title}</Link></h2>
          <p className="t-caption">{about(b)}</p>
          {groups.map(({ chapter, notes }) => <div key={chapter + notes[0].record.id}>
            {chapter && <h3 className="t-eyebrow">{chapter}</h3>}
            <ul className={styles.list}>
              {notes.map((n) => <li key={n.record.id} data-tint={n.color}>
                <Link href={noteHref(b, n.position, n.record.value.locator)}><blockquote data-look={n.record.value.style}>{n.quote}</blockquote></Link>
                {n.note && <NoteText note={n.note} />}
                <Tags tags={n.record.value.tags} />
                <p className={`t-caption ${styles.meta}`}><span>{n.position ? `Page ${n.position} · ` : ''}{new Date(n.record.updatedAt).toLocaleDateString()}</span>
                  {n.quote && <button type="button" className={pages.linkButton} onClick={() => setSharing({ quote: n.quote, book: b })}>Share</button>}</p>
              </li>)}
            </ul>
          </div>)}
          {!!pageNotes.length && <div>
            <h3 className="t-eyebrow">Page notes</h3>
            <ul className={styles.list}>
              {pageNotes.map((n) => <li key={n.id}>
                <NoteText note={n.note} />
                <Tags tags={n.tags} />
                <p className="t-caption"><Link href={noteHref(b, n.locator.locations?.position ?? 0, n.locator)}>{markPlace(n.locator, b.contents, b.pageLabels ?? [])}</Link> · {new Date(n.updatedAt).toLocaleDateString()}</p>
              </li>)}
            </ul>
          </div>}
        </section>)}
      </>}
  </>
}

/** Says what each colour is for (B7.3). A colour left empty keeps its own name. */
function ColorNames({ given, close }: { given: Record<string, string>; close: () => void }) {
  const [names, setNames] = useState(given)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  return <form className={styles.names} aria-label="Name colours" onSubmit={(event) => {
    event.preventDefault()
    setSaving(true)
    void nameColors(names).then(close).catch((e: Error) => { setError(e.message); setSaving(false) })
  }}>
    {Object.entries(highlightColors).map(([color, own], at) => <label key={color} data-tint={color}>{own}
      <input type="text" maxLength={40} autoFocus={at === 0} placeholder={own} value={names[color] ?? ''}
        onChange={(e) => setNames({ ...names, [color]: e.target.value })} />
    </label>)}
    {error && <p role="alert" className={pages.error}>{error}</p>}
    <div>
      <button type="submit" className={pages.secondaryButton} disabled={saving}>Save names</button>
      <button type="button" className={pages.secondaryButton} onClick={close}>Cancel</button>
    </div>
  </form>
}
