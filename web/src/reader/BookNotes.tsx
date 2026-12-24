import { useEffect, useRef, useState } from 'react'
import { notePage, type BookNote, type NoteTarget } from './bookNotesData'
import { NoteField, NoteText } from '../components/NoteText'
import { Tags } from '../components/Tags'
import { useColorNames } from './colorNames'
import { exportNotes } from './exportNotes'
import { TagsField } from './HighlightDialog'
import type { NotesBook } from './notes'
import type { BookNotesState } from './useBookNotes'
import styles from './reader.module.css'

export type ReaderNotes = {
  state: BookNotesState
  book: Pick<NotesBook, 'title' | 'authors' | 'contents' | 'pageCount' | 'pageLabels' | 'highlights' | 'marks'>
  pageTarget: (page: number) => NoteTarget
  go: (note: BookNote) => void
}

export function BookNotes({ notes, current, total, legacy }: {
  notes: ReaderNotes; current: number; total: number; legacy?: () => void
}) {
  const { state } = notes
  const [pendingDelete, setPendingDelete] = useState<string>()
  const [exporting, setExporting] = useState(false)
  const [exported, setExported] = useState(false)
  const [exportError, setExportError] = useState('')
  const { names } = useColorNames()
  // The editor goes away with the focus in it, when a note is saved or cancelled.
  const add = useRef<HTMLButtonElement>(null)
  const editing = !!state.draft, edited = useRef(editing)
  useEffect(() => {
    if (edited.current && !editing && (!document.activeElement || document.activeElement === document.body)) add.current?.focus({ preventScroll: true })
    edited.current = editing
  }, [editing])
  async function save() {
    if (!state.items?.length || exporting) return
    setExporting(true)
    setExported(false)
    setExportError('')
    try {
      setExported(await exportNotes(notes.book, names))
    } catch (cause) { setExportError((cause as Error).message) }
    finally { setExporting(false) }
  }
  return <div className={styles.bookNotes}>
    {!state.draft && <button ref={add} type="button" className={styles.control} aria-label="Note on this page" disabled={state.busy || !total || !current}
      onClick={() => state.begin(notes.pageTarget(current))}>+ Note on this page</button>}
    {state.draft && <NoteEditor key={state.draft.id ?? 'new-' + state.request} notes={notes} total={total} />}
    {state.notice && <p role="status">{state.notice}</p>}
    {state.error && <p role="alert">{state.error}</p>}
    {!!state.items?.length && <button type="button" className={styles.control} disabled={exporting}
      onClick={() => { void save() }}>Export Markdown</button>}
    {exported && <p role="status">Notes saved as Markdown.</p>}
    {exportError && <p role="alert">{exportError}</p>}
    {!state.items && !state.error && <p role="status">Loading notes…</p>}
    {state.items?.length === 0 && !state.draft &&
      <p>Add a page note here, or select book text and right-click <strong>Add note</strong>.</p>}
    {!!state.items?.length && <ul className={styles.noteCards} aria-label="Saved notes">
      {state.items.map((note) => {
        const page = notePage(note.target)
        return <li key={note.id}>
          <button type="button" className={styles.quoteJump} title="Go to note" onClick={() => notes.go(note)}>
            <NoteText note={note.body} links={false} />
            <Tags tags={note.tags} />
            <small>{page ? `Page ${page}` : 'Go to passage'}</small>
            {note.target.kind === 'text' && <span className={styles.noteExcerpt}>{note.target.text}</span>}
          </button>
          <div className={styles.noticeActions}>
            {pendingDelete === note.id ? <>
              <button type="button" className={styles.control} disabled={state.busy}
                onClick={() => { void state.remove(note).then((ok) => { if (ok) setPendingDelete(undefined) }) }}>Remove note</button>
              <button type="button" className={styles.control} disabled={state.busy}
                onClick={() => setPendingDelete(undefined)}>Keep note</button>
            </> : <>
              <button type="button" className={styles.control} disabled={state.busy}
                aria-label={`Edit note on ${page ? 'page ' + page : 'this passage'}`}
                onClick={() => state.begin(note.target, false, note)}>Edit</button>
              <button type="button" className={styles.control} disabled={state.busy || state.draft?.id === note.id}
                aria-label="Remove this note" onClick={() => setPendingDelete(note.id)}>Remove…</button>
            </>}
          </div>
        </li>
      })}
    </ul>}
    {legacy && <button type="button" className={styles.control} onClick={legacy}>Search and filter</button>}
  </div>
}

function NoteEditor({ notes, total }: { notes: ReaderNotes; total: number }) {
  const { state } = notes
  const draft = state.draft!
  const page = notePage(draft.target)
  const pageInput = draft.pageInput ?? (page ? String(page) : '')
  const choosePage = !draft.id && draft.target.kind === 'page'
  const validPage = !choosePage || (Number.isInteger(Number(pageInput)) && Number(pageInput) >= 1 && Number(pageInput) <= total)
  // Opened from a dialog, the field can't take the focus until the dialog has gone, and WebKit then
  // drops it. This runs once it has gone, and has given the focus back.
  const form = useRef<HTMLFormElement>(null)
  useEffect(() => { form.current?.querySelector('textarea')?.focus({ preventScroll: true }) }, [])
  return <form ref={form} className={styles.noteEditor} aria-label={draft.id ? 'Edit note' : 'New note'} onSubmit={(event) => {
    event.preventDefault()
    if (validPage) void state.save(choosePage ? notes.pageTarget(Number(pageInput)) : undefined)
  }}>
    <strong>{draft.id ? 'Edit note' : 'New note'}</strong>
    {choosePage ? <label>Page number
      <input type="number" min={1} max={total} required value={pageInput} disabled={state.busy}
        onChange={(event) => state.setPageInput(event.currentTarget.value)} />
    </label> : page ? <small>Page {page}</small> : null}
    {draft.target.kind === 'text' && <blockquote>{draft.target.text}</blockquote>}
    <NoteField label="Note" autoFocus value={draft.body} change={state.setBody} disabled={state.busy} />
    <TagsField value={draft.tags} change={state.setTags} disabled={state.busy} />
    <div className={styles.noticeActions}>
      <button type="submit" className={styles.control} disabled={state.busy || !draft.body.trim() || !validPage}>Save note</button>
      <button type="button" className={styles.control} disabled={state.busy} onClick={state.cancel}>Cancel</button>
    </div>
  </form>
}
