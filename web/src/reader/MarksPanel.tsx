import { useState } from 'react'
import type { ReadingLocator } from '../api'
import { NoteField, NoteText } from '../components/NoteText'
import { Tags } from '../components/Tags'
import { TagsField } from './HighlightDialog'
import type { Mark, MarkKind } from './marks'
import { typedTags } from './notes'
import type { MarksState } from './useMarks'
import styles from './reader.module.css'

export type ReaderMarks = {
  state: MarksState
  /** Where a mark made now goes, once the page is ready. */
  current?: () => ReadingLocator
  /** The marks on the page being shown. */
  here: Mark[]
  /** A saved place in words, such as "Page 14 · Chapter 2". */
  place: (locator: ReadingLocator) => string
  jump: (locator: ReadingLocator) => boolean | Promise<boolean>
}

type Editing = { kind: MarkKind; mark?: Mark; locator?: ReadingLocator; text: string; tags: string }

/** Adds, names, lists and removes bookmarks and, with `notes`, page notes (B4.2). */
export function MarksPanel({ marks, notes, afterJump }: { marks: ReaderMarks; notes?: boolean; afterJump?: () => void }) {
  const { state, current, here, place } = marks
  const [editing, setEditing] = useState<Editing>()
  const [notice, setNotice] = useState('')
  const [lost, setLost] = useState(false)
  const marked = here.filter((mark) => mark.kind === 'bookmark')
  const busy = state.saving || !state.marks

  async function act(change: Promise<boolean>, done: string) {
    setNotice('')
    setLost(false)
    if (await change) setNotice(done)
  }

  async function toggle() {
    if (!marked.length) {
      if (!current) return
      const at = current()
      await act(state.add('bookmark', at), `Bookmark added at ${place(at)}.`)
      return
    }
    // A bigger screen can hold several of a smaller one's bookmarks.
    for (const mark of marked) await act(state.remove(mark), 'Bookmark removed.')
  }

  function editor(edit: Editing) {
    const note = edit.kind === 'pageNote'
    return <form className={styles.markEditor} aria-label={note ? 'Page note' : 'Bookmark name'} onSubmit={(event) => {
      event.preventDefault()
      const saved = edit.mark ? state.write(edit.mark, edit.text, typedTags(edit.tags))
        : edit.locator && state.add(edit.kind, edit.locator, edit.text, typedTags(edit.tags))
      if (saved) void saved.then((ok) => {
        if (!ok) return
        setEditing(undefined)
        setNotice(note ? 'Page note saved.' : 'Bookmark named.')
      })
    }}>
      {note ? <>
        <NoteField label="Page note" autoFocus value={edit.text} change={(text) => setEditing({ ...edit, text })} />
        <TagsField value={edit.tags} change={(tags) => setEditing({ ...edit, tags })} />
      </> : <label>Name
          <input type="text" maxLength={200} autoFocus value={edit.text}
            onChange={(event) => setEditing({ ...edit, text: event.target.value })} />
        </label>}
      {edit.locator && <small>{place(edit.locator)}</small>}
      <div className={styles.noticeActions}>
        <button type="submit" className={styles.control} disabled={state.saving || (note && !edit.text.trim())}>Save</button>
        <button type="button" className={styles.control} onClick={() => setEditing(undefined)}>Cancel</button>
      </div>
    </form>
  }

  function list(kind: MarkKind) {
    const items = state.marks?.filter((mark) => mark.kind === kind) ?? []
    if (!items.length) return null
    const what = kind === 'bookmark' ? 'bookmark' : 'page note'
    return <ul className={styles.bookmarkList} aria-label={kind === 'bookmark' ? 'Bookmarks' : 'Page notes'}>
      {items.map((mark) => <li key={mark.id} data-here={here.includes(mark) || undefined}>
        {editing?.mark?.id === mark.id ? editor(editing) : <>
          <button type="button" className={styles.markJump} title={`Go to ${what}`} onClick={() => {
            setLost(false)
            void Promise.resolve(marks.jump(mark.locator)).then((ok) => { if (ok) afterJump?.(); else setLost(true) })
          }}>
            {mark.note && (kind === 'bookmark' ? <span className={styles.markText}>{mark.note}</span> : <NoteText note={mark.note} links={false} />)}
            <Tags tags={mark.tags} />
            <span className={mark.note ? styles.markPlace : undefined}>{place(mark.locator)}</span>
          </button>
          <button type="button" className={styles.control} disabled={busy}
            aria-label={`${kind === 'bookmark' ? 'Rename' : 'Edit'} ${what}: ${mark.note || place(mark.locator)}`}
            onClick={() => setEditing({ kind, mark, text: mark.note, tags: mark.tags?.join(', ') ?? '' })}>{kind === 'bookmark' ? 'Name' : 'Edit'}</button>
          <button type="button" className={styles.control} disabled={busy}
            aria-label={`Remove ${what}: ${mark.note || place(mark.locator)}`}
            onClick={() => { void act(state.remove(mark), kind === 'bookmark' ? 'Bookmark removed.' : 'Page note removed.') }}>Remove</button>
        </>}
      </li>)}
    </ul>
  }

  return <section className={styles.bookmarkPane} aria-label="Saved bookmarks">
    <div className={styles.bookmarkActions}>
      <button type="button" className={styles.control} disabled={busy || (!current && !marked.length)} aria-pressed={marked.length > 0}
        onClick={() => { void toggle() }}>{marked.length ? 'Remove bookmark' : 'Add bookmark'}</button>
      {notes && <button type="button" className={styles.control} disabled={busy || !current}
        onClick={() => setEditing({ kind: 'pageNote', locator: current?.(), text: '', tags: '' })}>Add page note</button>}
      {state.error && !state.marks && <button type="button" className={styles.control} onClick={state.retry}>Retry</button>}
    </div>
    {editing && !editing.mark && editor(editing)}
    {!state.marks && !state.error && <p role="status">Loading bookmarks…</p>}
    <p role="status">{notice}</p>
    {state.marks && !state.marks.some((mark) => notes || mark.kind === 'bookmark') &&
      <p>{notes ? 'No bookmarks or page notes yet.' : 'No bookmarks yet.'}</p>}
    {(state.error || lost) && <p role="alert">{state.error || 'Could not open this saved position.'}</p>}
    {list('bookmark')}
    {notes && <>
      {state.marks?.some((mark) => mark.kind === 'pageNote') && <h3 className="t-caption">Page notes</h3>}
      {list('pageNote')}
    </>}
  </section>
}
