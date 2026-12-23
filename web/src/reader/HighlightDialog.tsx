import { NoteField } from '../components/NoteText'
import { tints } from './highlightTints'
import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

/** Writes a highlight's note and picks its colour. */
export function HighlightDialog({ existing, quote, note, color, change, save, remove, close, saving, error }: {
  existing: boolean; quote?: string; note: string; color: string
  change: (next: { note?: string; color?: string }) => void
  save: () => void; remove: () => void; close: () => void; saving: boolean; error: string
}) {
  return <ReaderDialog title={existing ? 'Edit highlight' : 'Add note'} close={close} initialFocus="textarea">
    <form className={styles.noteForm} onSubmit={(event) => {
      event.preventDefault()
      save()
    }}>
      <blockquote>{quote}</blockquote>
      <NoteField label="Note" value={note} change={(next) => change({ note: next })} />
      <label>Color
        <select value={color} onChange={(e) => change({ color: e.target.value })}>
          {Object.keys(tints).map((name) => <option key={name} value={name}>{name}</option>)}
        </select>
      </label>
      {error && <p role="alert">{error}</p>}
      <div className={styles.noticeActions}>
        {existing && <button className={styles.control} type="button" disabled={saving} onClick={remove}>Delete</button>}
        <button className={styles.control} type="button" onClick={close}>Cancel</button>
        <button className={styles.control} type="submit" disabled={saving}>Save</button>
      </div>
    </form>
  </ReaderDialog>
}
