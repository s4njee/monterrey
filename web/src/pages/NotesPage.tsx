// Highlights and notes from every book (backlog B7.1): search, filters by book and colour,
// and an export of them all as Markdown. The rules are the app's too (design/notes.json).
import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { api, detailHref, readerHref, type ReadingLocator } from '../api'
import { desktop, downloadFile, saveNotesZip } from '../platform'
import { markPlace } from '../reader/marks'
import { colorNames, filterNotes, notesFiles, type NotesBook } from '../reader/notes'
import { radioKeys } from '../reader/radioKeys'
import { zipFiles } from '../zip'
import { NoteText } from '../components/NoteText'
import { Link } from '../components/Link'
import styles from './notes.module.css'
import pages from './pages.module.css'

/** Where a note opens: comics by page, and books by the passage. */
function openHref({ id, format }: NotesBook, position: number, locator: ReadingLocator | undefined) {
  if (format !== 'epub' && format !== 'pdf' || !locator?.href) return readerHref(id, { page: position || undefined })
  const { progression, totalProgression } = locator.locations ?? {}
  return readerHref(id, { locator: {
    href: locator.href, type: locator.type, locations: { position: Math.max(1, position), progression, totalProgression },
    ...(format === 'epub' && locator.text ? { text: locator.text } : {}),
  } })
}

export function NotesPage({ actions, serverName }: { actions?: ReactNode; serverName?: string }) {
  const [books, setBooks] = useState<NotesBook[]>()
  const [query, setQuery] = useState('')
  const [book, setBook] = useState('')
  const [color, setColor] = useState<string>()
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [exporting, setExporting] = useState(false)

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
  const shown = useMemo(() => filterNotes(books ?? [], { book: chosenBook, color: chosenColor, query }), [books, chosenBook, chosenColor, query])
  const count = (b: NotesBook) => b.highlights.length + b.marks.length
  const about = (b: NotesBook) => [b.authors.join(', '), desktop && serverName && (b.synced ? `Syncs with ${serverName}` : 'Only on this computer')]
    .filter(Boolean).join(' · ')

  async function exportAll() {
    if (!books) return
    setExporting(true)
    setMessage('')
    setError('')
    try {
      const zip = new Blob([zipFiles(notesFiles(books))], { type: 'application/zip' })
      if (!desktop) downloadFile(`Cafe notes ${new Date().toLocaleDateString('sv')}.zip`, zip)
      else if ((await saveNotesZip(zip)).saved) setMessage('Notes saved.')
    } catch (e) { setError((e as Error).message) }
    finally { setExporting(false) }
  }

  return <>
    <header className={pages.header}>
      <h1 className="t-screen-title">Notes</h1>
      <nav className={pages.headerActions} aria-label="Account controls">{actions}</nav>
    </header>
    <div className={pages.rule} />
    {message && <p role="status" className="t-caption">{message}</p>}
    {error && <p role="alert" className={pages.error}>{error}</p>}
    {!books ? !error && <p role="status">Loading notes…</p>
      : !books.length ? <p className="t-body">Highlights and notes from every book show here.</p> : <>
        <div className={styles.tools}>
          <input type="search" aria-label="Search quotes and notes" placeholder="Search quotes and notes" value={query}
            onChange={(e) => setQuery(e.target.value)} />
          <select aria-label="Book" value={chosenBook} onChange={(e) => setBook(e.target.value)}>
            <option value="">All books</option>
            {books.map((b) => <option key={b.id} value={b.id}>{b.title} · {count(b)}</option>)}
          </select>
          <button type="button" className={pages.secondaryButton} disabled={exporting} onClick={() => void exportAll()}>Export all</button>
        </div>
        {used.size > 1 && <div className={styles.colors} role="radiogroup" aria-label="Filter by colour" onKeyDown={radioKeys}>
          <button type="button" role="radio" aria-checked={!chosenColor} tabIndex={chosenColor ? -1 : 0} onClick={() => setColor(undefined)}>All colours</button>
          {Object.entries(colorNames).filter(([id]) => used.has(id)).map(([id, name]) =>
            <button key={id} type="button" role="radio" aria-checked={chosenColor === id} tabIndex={chosenColor === id ? 0 : -1} data-tint={id}
              onClick={() => setColor(id)}>{name}</button>)}
        </div>}
        {!shown.length && <p role="status">No notes match.</p>}
        {shown.map(({ book: b, groups, pageNotes }) => <section key={b.id} className={styles.book} aria-label={b.title}>
          <h2 className="t-card-title"><Link href={detailHref(b.id)}>{b.title}</Link></h2>
          <p className="t-caption">{about(b)}</p>
          {groups.map(({ chapter, notes }) => <div key={chapter + notes[0].record.id}>
            {chapter && <h3 className="t-eyebrow">{chapter}</h3>}
            <ul className={styles.list}>
              {notes.map((n) => <li key={n.record.id} data-tint={n.color}>
                <Link href={openHref(b, n.position, n.record.value.locator as ReadingLocator)}><blockquote>{n.quote}</blockquote></Link>
                {n.note && <NoteText note={n.note} />}
                <p className="t-caption">{n.position ? `Page ${n.position} · ` : ''}{new Date(n.record.updatedAt).toLocaleDateString()}</p>
              </li>)}
            </ul>
          </div>)}
          {!!pageNotes.length && <div>
            <h3 className="t-eyebrow">Page notes</h3>
            <ul className={styles.list}>
              {pageNotes.map((n) => <li key={n.id}>
                <NoteText note={n.note} />
                <p className="t-caption"><Link href={openHref(b, n.locator.locations?.position ?? 0, n.locator)}>{markPlace(n.locator, b.contents, b.pageLabels ?? [])}</Link> · {new Date(n.updatedAt).toLocaleDateString()}</p>
              </li>)}
            </ul>
          </div>}
        </section>)}
      </>}
  </>
}
