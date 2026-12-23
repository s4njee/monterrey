// Notes and highlights for a book (plan S5.3.1/S5.3.2): grouped by chapter,
// filtered by colour or text, opened in the reader, exported as Markdown.
import { useState } from 'react'
import type { Chapter } from '../api'
import { desktop, saveNotesMarkdown } from '../platform'
import { colorNames, groupNotes, notesMarkdown, type NoteRecord } from './notes'
import { NoteText } from '../components/NoteText'
import { radioKeys } from './radioKeys'
import styles from './reader.module.css'

export function NotesPanel({ records, chapters, pageCount, title, authors, go, edit }: {
  records: NoteRecord[]
  chapters: Chapter[]
  pageCount: number
  title: string
  authors: string[]
  go: (record: NoteRecord) => void
  edit: (record: NoteRecord) => void
}) {
  const [query, setQuery] = useState('')
  const [color, setColor] = useState<string>()
  const [exporting, setExporting] = useState(false)
  const [saved, setSaved] = useState(false)
  const [exportError, setExportError] = useState('')
  const live = records.filter((r) => !r.value.deleted)
  const used = new Set(live.map((r) => r.value.color ?? 'paper'))
  const groups = groupNotes(live, chapters, pageCount, query, color)

  async function download() {
    const markdown = notesMarkdown({ title, authors, highlights: live, contents: chapters, pageCount })
    if (desktop) {
      setExporting(true)
      setSaved(false)
      setExportError('')
      try {
        setSaved((await saveNotesMarkdown(title, markdown)).saved)
      } catch (error) {
        setExportError((error as Error).message)
      } finally {
        setExporting(false)
      }
      return
    }
    const blob = new Blob([markdown], { type: 'text/markdown' })
    const link = document.createElement('a')
    link.href = URL.createObjectURL(blob)
    link.download = `${title.replace(/[\\/:*?"<>|]+/g, '').trim() || 'notes'} - notes.md`
    link.click()
    setTimeout(() => URL.revokeObjectURL(link.href), 1000)
  }

  if (!live.length) return <p>No notes or highlights yet.</p>
  return <div className={styles.notesPanel}>
    <div className={styles.notesTools}>
      <input type="search" value={query} onChange={(e) => setQuery(e.target.value)}
        placeholder="Search notes" aria-label="Search notes" />
      <button type="button" className={styles.control} disabled={exporting} onClick={() => { void download() }}>Export Markdown</button>
    </div>
    {saved && <p role="status">Notes saved as Markdown.</p>}
    {exportError && <p role="alert">{exportError}</p>}
    {used.size > 1 && <div className={styles.colorFilter} role="radiogroup" aria-label="Filter by colour" onKeyDown={radioKeys}>
      <button type="button" role="radio" aria-checked={!color} tabIndex={color ? -1 : 0} onClick={() => setColor(undefined)}>All</button>
      {Object.entries(colorNames).filter(([id]) => used.has(id)).map(([id, name]) =>
        <button key={id} type="button" role="radio" aria-checked={color === id} tabIndex={color === id ? 0 : -1} data-tint={id}
          onClick={() => setColor(id)}>{name}</button>)}
    </div>}
    {groups.length === 0 && <p role="status">No notes match.</p>}
    {groups.map(({ chapter, notes }) => <section key={chapter + notes[0].record.id}>
      <h3 className="t-eyebrow">{chapter || 'Notes'}</h3>
      <ul className={styles.notesList}>
        {notes.map((n) => <li key={n.record.id} data-tint={n.color}>
          <blockquote>{n.quote || 'Selected passage'}</blockquote>
          {n.note && <NoteText note={n.note} />}
          <p className={styles.noteMeta}>Page {n.position} · {new Date(n.record.updatedAt).toLocaleDateString()}</p>
          <button type="button" className={styles.control} onClick={() => go(n.record)}>Go to passage</button>
          <button type="button" className={styles.control} onClick={() => edit(n.record)}>Edit</button>
        </li>)}
      </ul>
    </section>)}
  </div>
}
