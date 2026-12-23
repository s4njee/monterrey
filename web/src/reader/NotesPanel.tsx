// Notes and highlights for a book (plan S5.3.1/S5.3.2): grouped by chapter, with the notes on
// its pages (B7.9), filtered by colour, tag or text, opened in the reader, exported as Markdown.
import { useState } from 'react'
import type { ReadingLocator } from '../api'
import { NoteText } from '../components/NoteText'
import { ShareQuote } from '../components/ShareQuote'
import { Tags } from '../components/Tags'
import { desktop } from '../platform'
import { useColorNames } from './colorNames'
import { exportNotes } from './exportNotes'
import { markPlace } from './marks'
import { filterNotes, tagsIn, type NoteRecord, type NotesBook } from './notes'
import { radioKeys } from './radioKeys'
import styles from './reader.module.css'

export function NotesPanel({ book, go, jump, edit }: {
  book: Pick<NotesBook, 'title' | 'authors' | 'contents' | 'pageCount' | 'pageLabels' | 'highlights' | 'marks'>
  go: (record: NoteRecord) => void
  jump: (locator: ReadingLocator) => void
  edit: (record: NoteRecord) => void
}) {
  const { names } = useColorNames()
  const [query, setQuery] = useState('')
  const [color, setColor] = useState<string>()
  const [tag, setTag] = useState('')
  const [exporting, setExporting] = useState(false)
  const [saved, setSaved] = useState(false)
  const [sharing, setSharing] = useState('')
  const [exportError, setExportError] = useState('')
  const used = new Set(book.highlights.filter((r) => !r.value.deleted).map((r) => r.value.color ?? 'paper'))
  const tags = tagsIn([book])
  const [everything] = filterNotes([book])
  const [shown] = filterNotes([book], { query, color: color && used.has(color) ? color : undefined, tag: tags.includes(tag) ? tag : '' })

  async function download() {
    setExporting(true)
    setSaved(false)
    setExportError('')
    try { setSaved(await exportNotes(book, names) && desktop) } catch (error) { setExportError((error as Error).message) }
    finally { setExporting(false) }
  }

  if (!everything) return <p>No notes or highlights yet.</p>
  return <div className={styles.notesPanel}>
    <div className={styles.notesTools}>
      <input type="search" value={query} onChange={(e) => setQuery(e.target.value)}
        placeholder="Search notes" aria-label="Search notes" />
      {!!tags.length && <select aria-label="Tag" value={tags.includes(tag) ? tag : ''} onChange={(e) => setTag(e.target.value)}>
        <option value="">All tags</option>
        {tags.map((name) => <option key={name}>{name}</option>)}
      </select>}
      <button type="button" className={styles.control} disabled={exporting} onClick={() => { void download() }}>Export Markdown</button>
    </div>
    {sharing && <ShareQuote quote={sharing} book={book} close={() => setSharing('')} />}
    {saved && <p role="status">Notes saved as Markdown.</p>}
    {exportError && <p role="alert">{exportError}</p>}
    {used.size > 1 && <div className={styles.colorFilter} role="radiogroup" aria-label="Filter by colour" onKeyDown={radioKeys}>
      <button type="button" role="radio" aria-checked={!color} tabIndex={color ? -1 : 0} onClick={() => setColor(undefined)}>All</button>
      {Object.entries(names).filter(([id]) => used.has(id)).map(([id, name]) =>
        <button key={id} type="button" role="radio" aria-checked={color === id} tabIndex={color === id ? 0 : -1} data-tint={id}
          onClick={() => setColor(id)}>{name}</button>)}
    </div>}
    {!shown && <p role="status">No notes match.</p>}
    {shown?.groups.map(({ chapter, notes }) => <section key={chapter + notes[0].record.id}>
      <h3 className="t-eyebrow">{chapter || 'Notes'}</h3>
      <ul className={styles.notesList}>
        {notes.map((n) => <li key={n.record.id} data-tint={n.color}>
          <blockquote data-look={n.record.value.style}>{n.quote || 'Selected passage'}</blockquote>
          {n.note && <NoteText note={n.note} />}
          <Tags tags={n.record.value.tags} />
          <p className={styles.noteMeta}>Page {n.position} · {new Date(n.record.updatedAt).toLocaleDateString()}</p>
          <button type="button" className={styles.control} onClick={() => go(n.record)}>Go to passage</button>
          <button type="button" className={styles.control} onClick={() => edit(n.record)}>Edit</button>
          {n.quote && <button type="button" className={styles.control} onClick={() => setSharing(n.quote)}>Share</button>}
        </li>)}
      </ul>
    </section>)}
    {!!shown?.pageNotes.length && <section>
      <h3 className="t-eyebrow">Page notes</h3>
      <ul className={styles.notesList}>
        {shown.pageNotes.map((n) => <li key={n.id}>
          <NoteText note={n.note} />
          <Tags tags={n.tags} />
          <p className={styles.noteMeta}>{markPlace(n.locator, book.contents, book.pageLabels ?? [])} · {new Date(n.updatedAt).toLocaleDateString()}</p>
          <button type="button" className={styles.control} onClick={() => jump(n.locator)}>Go to page</button>
        </li>)}
      </ul>
    </section>}
  </div>
}
