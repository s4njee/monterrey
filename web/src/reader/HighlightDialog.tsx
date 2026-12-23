import { NoteField } from '../components/NoteText'
import { useColorNames } from './colorNames'
import { ReaderDialog } from './ReaderDialog'
import type { HighlightDraft } from './useHighlights'
import styles from './reader.module.css'

/** Writes a highlight's note and tags, and picks its colour and style. */
export function HighlightDialog({ draft, change, save, remove, close, saving, error }: {
  draft: HighlightDraft; change: (next: Partial<HighlightDraft>) => void
  save: () => void; remove: () => void; close: () => void; saving: boolean; error: string
}) {
  const { names } = useColorNames()
  const existing = draft.updatedAt > 0
  return <ReaderDialog title={existing ? 'Edit highlight' : 'Add note'} close={close} initialFocus="textarea">
    <form className={styles.noteForm} onSubmit={(event) => {
      event.preventDefault()
      save()
    }}>
      <blockquote>{draft.quote}</blockquote>
      <NoteField label="Note" value={draft.note} maxLength={3500} change={(note) => change({ note })} />
      <TagsField value={draft.tags} change={(tags) => change({ tags })} />
      <div className={styles.noteLook}>
        <label>Color
          <select value={draft.color} onChange={(e) => change({ color: e.target.value })}>
            {Object.entries(names).map(([color, name]) => <option key={color} value={color}>{name}</option>)}
          </select>
        </label>
        <label>Style
          <select value={draft.style} onChange={(e) => change({ style: e.target.value as HighlightDraft['style'] })}>
            <option value="highlight">Highlight</option>
            <option value="underline">Underline</option>
          </select>
        </label>
      </div>
      {error && <p role="alert">{error}</p>}
      <div className={styles.noticeActions}>
        {existing && <button className={styles.control} type="button" disabled={saving} onClick={remove}>Delete</button>}
        <button className={styles.control} type="button" onClick={close}>Cancel</button>
        <button className={styles.control} type="submit" disabled={saving}>Save</button>
      </div>
    </form>
  </ReaderDialog>
}

export function TagsField({ value, change, disabled }: { value: string; change: (tags: string) => void; disabled?: boolean }) {
  return <label>Tags
    <input type="text" value={value} maxLength={840} placeholder="Separated by commas" autoCapitalize="none" disabled={disabled}
      onChange={(event) => change(event.target.value)} />
  </label>
}
